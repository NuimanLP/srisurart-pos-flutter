# 07 — CI/CD และการ deploy (เอกสารเจ้าของเรื่อง)

> เอกสารนี้เป็น**เจ้าของ**เรื่อง pipeline, environment, secret, การ deploy และ rollback —
> ช่องว่างที่เปิดค้างตั้งแต่ `docs/BACKEND_DEPLOYMENT.md` ถูกลบใน `ec24f79` (ดู `00_INDEX.md`)
> การตัดสินใจอยู่ใน [ADR-0013](adr/0013-cicd-toolchain.md) · ศัพท์ที่ใช้ตรงกับ [`CONTEXT.md`](../../CONTEXT.md)
> ที่ root (gate / status check / artefact / image / release / deploy / rollback / provision)
> **เอกสารนี้ขัดกับ ADR เมื่อไร ยึด ADR**

สถานะ 2026-09-10: **ออกแบบเสร็จ ผ่าน scrutinize 3 รอบ (แบบ / spec / ticket) · #61 และ #62 merge แล้ว (#70, #69) — image ทั้งสองอยู่บน GHCR และ public แล้ว** — spec = **#60**,
ticket ใต้ #10: #61 `ci.4` · #62 `ci.5` · #63 `ops.1` · #64 `ops.2` · #65 `cd.1` (รอ #61 #62) · #66 `ops.3` (รอ #64) ·
#67 `cd.2` (รอ #65) · #39 และ #44 ได้ comment ปรับขอบเขต

สถานะ 2026-09-14 (ปิดรอบ): 🔴 **`.github/workflows/deploy.yml` ยังไม่มีจริง** — #67 ถูกปิดไป 2026-09-13 โดยไม่เคยมี
workflow ใน git history (branch `feat/67-auto-deploy` ก็ไม่มี) จึงเปิด #67 ใหม่แล้ว · ลูกศร "merge → deploy.yml"
ใน §2 และ §6.1 จึงเป็น**แบบ** ไม่ใช่ของที่ทำงานอยู่ — ตอนนี้ deploy คือรัน `ansible-playbook` ด้วยมือ ·
ตั้งแต่ #147 ขั้น POS ใน `deploy.yml` (playbook) ใช้ `pos_compose_files` ไม่มี `monitoring.yml` ส่วน overlay อยู่ใน
`block`/`rescue` ทั้งหมด · ยังไม่เคยรันบน VM จริง (**แก้ 2026-09-30:** ไม่จริงแล้ว — runner #67 deploy `e50f4fa` ถึง `mob04` จริงครั้งแรก 2026-09-30, `.current_sha` + `/health/ready` 200 — `docs/handoff_log/session-2026-09-30-first-runner-deploy.md`)

สถานะ 2026-09-15 (**#67** `cd.2`): **`.github/workflows/deploy.yml` มีแล้ว** แต่รันไม่ได้จนกว่าเจ้าของจะทำ §6.2 ครบ ·
VM `demo` อยู่ในเครือข่ายมหาวิทยาลัย GitHub-hosted runner ต่อไม่ถึง → เจ้าของเลือก **self-hosted runner บน VM**
([ADR-0013 addendum 2026-09-15](adr/0013-cicd-toolchain.md)) · runner รันเป็น `gha-runner` (ไม่มี docker) และสั่งได้แค่
`sudo -u deploy /usr/local/bin/pos-deploy` ซึ่งรัน `deploy/ansible/deploy.yml` ตัวเดิมแบบ `ansible_connection=local` บน VM และ
rollback อัตโนมัติเมื่อ playbook fail · ส่วนใดของ §2/§5/§6 ที่พูดถึง "SSH จาก Actions" ให้อ่านตาม addendum

สถานะ 2026-09-21 (**#366** `cd.decision`): เจ้าของเลือก **option 3** — คง auto-trigger เดิม (`workflow_run`
ทุก green `main`) แต่เปิด **required reviewer (`NuimanLP`) บน GitHub Environment `demo`** ก่อน job `deploy`
จะถูกส่งให้ runner (เปิดจริงแล้วผ่าน `gh api`, ไม่ใช่แค่เอกสาร — ดู [ADR-0013 addendum 2026-09-21](adr/0013-cicd-toolchain.md))
· นี่คือกลไกกัน deploy ทับเดโม: merge ยัง trigger workflow เหมือนเดิมทุกครั้ง แต่ job `deploy` ค้างที่สถานะ
*Waiting for review* จนกว่าจะมีคนกด approve — ไม่กด = ไม่มีอะไรถึง VM · เคยขัดกับ #335 D9 ("deploy ด้วย
Ansible ด้วยมือ") จนกระทั่งตีความใหม่แล้วว่า D9 คือ runbook สำรองตอน runner ของ #67 ยัง offline (ซึ่ง §6.1
บันทึกไว้อยู่แล้ว) ไม่ใช่นโยบาย trigger — ไม่ขัดกันจริง 🔴 §6.2 ข้อ 2 ด้านล่างเขียนไว้ตอน "demo deploy
อัตโนมัติไม่มีคนอนุมัติ" — ค่านั้นล้าสมัยแล้ว อ่านหมายเหตุตรงนั้นก่อนรันคำสั่งซ้ำ

สถานะ 2026-09-23 (**ตรวจกับของจริง** — ไฟล์ใน repo + `gh api` แบบอ่านอย่างเดียว ไม่ได้แตะ setting ใด ๆ):
🔴 **CD ยังไม่เคยส่ง release ถึง `mob04` สักครั้ง** — ห้ามอ่านส่วนใดของเอกสารนี้ว่า "deploy ทำงานอยู่บน VM"
**อัปเดต 2026-09-30:** ข้อความนี้ล้าสมัยแล้ว — runner ลงทะเบียนและ deploy จริงครั้งแรกสำเร็จ (ดูข้อ "runner" ด้านล่าง) · ข้อความสถานะ 2026-09-23 ที่เหลือเก็บไว้เป็นประวัติ ยกเว้นที่มีเครื่องหมายอัปเดตกำกับ
* ~~**ทางตันหลักอยู่นอก repo:**~~ **คลี่คลายแล้ว 2026-09-29:** `docker pull ghcr.io/…:<SHA เต็ม>` จาก `mob04` สำเร็จจริง และ TLS
  จาก VM ไป `ghcr.io`, `registry-1.docker.io`, `gcr.io`, `github.com`, `api.github.com`, `*.actions.githubusercontent.com`
  verify ผ่านหมด — ใบของ FortiGate ตอนนี้มี SAN `*.ghcr.io`/`ghcr.io` · ข้อความเดิม (2026-09-23) เก็บไว้ด้านล่างเป็นประวัติ ·
  ถ้าอาการกลับมา ดูแถว `x509` ใน §7 — FortiGate ของคณะทำ SSL deep inspection ขาออกของ `mob04` แล้วตอบ `ghcr.io` ด้วยใบประจำเครื่อง
  (`O=Fortinet, OU=FortiGate, CN=FG3K4ETB19900078`) ที่**ไม่มี SAN** → `docker compose pull` ตายด้วย
  `x509: certificate is not valid for any names` · trust CA ของ Fortinet ก็ไม่ช่วย (hostname verification ล้มอยู่ดี) ·
  ปิดทั้งสองทางพร้อมกัน — Ansible ด้วยมือ (#335 D9) และ runner ของ #67 (ใช้ Docker daemon ตัวเดียวกัน) · ทางแก้จริงทางเดียว
  คือฝ่ายเครือข่ายยกเว้น `ghcr.io` (และ `registry-1.docker.io`, `gcr.io`) ให้ `172.30.58.20` · `docker save`/`load` ด้วยมือ
  เป็นแค่ทางกู้วันเดโม **ไม่ใช่ CD** ห้ามบันทึกว่าเป็น CD · หลักฐาน:
  [`handoff_demo-335-merge-and-cd-blocked_21_09_2026.md`](../handoff_log/handoff_demo-335-merge-and-cd-blocked_21_09_2026.md) §4.7
* **runner ติดตั้งแล้ว 2026-09-30:** `mob04-demo` (v2.337.0 linux-x64, ตรวจ sha256; label `self-hosted`/`Linux`/`X64`/`srisurart-demo-deploy`;
  service user `gha-runner` กลุ่มเดียว; `/etc/sudoers.d/pos-deploy` ลงแล้ว sudo self-test ผ่าน) ผ่าน `deploy/scripts/setup-mob04-runner.sh` ·
  `gh api …/actions/runners` = 1 online · **deploy จริงครั้งแรก:** run `36591519465` (`e50f4fa`) `NuimanLP` อนุมัติ, job ทั้งสองเขียว
  (deploy 2m3s, hook อนุญาต), Ansible `ok=48 changed=27 failed=0 ignored=2` (ignored 1 = ไม่มี `.current_sha` ครั้งแรก — คาดไว้),
  pull จาก GHCR ผ่าน · หลักฐานบน VM: `/opt/pos/.current_sha` = `e50f4fa983cada763e1e6ba4d7c84509682f58e0`, `/health/ready` = 200
  (postgres, redisCache, redisQueue up) · **rollback ด้วย `workflow_dispatch` พิสูจน์แล้ว** (run `36687687309`, ภาคบ่ายในไฟล์เดียวกัน) · ~~ยังไม่พิสูจน์: auto-rollback เมื่อ deploy ล้ม~~ (**แก้ 2026-09-30:** พิสูจน์แล้ว run `36720675552` แดงตามออกแบบ) ·
  [`session-2026-09-30-first-runner-deploy.md`](../handoff_log/session-2026-09-30-first-runner-deploy.md)
* **Environment `demo`:** `required_reviewers` [`NuimanLP`] ✅ (ตรงกับ #366) · **2026-09-30:** `deployment_branch_policy` =
  `{protected_branches:false, custom_branch_policies:true}` + branch policy `main` (เจ้าของอนุมัติ) — ข้อ 2 ของ §6.2 มีผลแล้ว
* **fork PR approval** = `all_external_contributors` ตั้งแล้ว 2026-09-30 (เจ้าของอนุมัติ; เดิม `first_time_contributors`) — ครบตามที่ §6.2 ข้อ 1 และ ADR-0013 addendum 2026-09-15 บังคับก่อนมี runner
* **run สีเขียวของ *Deploy (demo)* ไม่ใช่หลักฐานว่า deploy แล้ว** — ถ้า GHCR ยังไม่มี image ครบ job `deploy` ถูก skip
  (`needs.resolve.outputs.images_ready == 'true'`, `.github/workflows/deploy.yml:140`) แต่ workflow ยังรายงาน *success* โดยมีแค่
  `resolve release` ที่รัน · หลักฐานเดียวคือ `/opt/pos/.current_sha` บน VM
* **สังเกตจริง 2026-09-23 (ไม่ใช่ข้อพิสูจน์):** run ของ `d3a2801` มี job `deploy` ค้างสถานะ *waiting* (รออนุมัติ) มาตั้งแต่
  2026-09-22 และ run ของ `616c187` ที่ใหม่กว่ามี job `deploy` เป็น *pending* ต่อคิวอยู่ข้างหลัง — คือ run ที่รออนุมัติ**ไม่ถูกแทน**
  ด้วย run ใหม่ ตรงกับ "ผลเสียที่แย่สุด" ที่ ADR-0013 addendum 2026-09-21 คาดไว้ (ต้อง approve ทีละตัว, SHA เก่า deploy ก่อน) ·
  (2026-09-30: คิวนี้เคลียร์แล้ว — run เก่าถูกยกเลิก, deploy `e50f4fa` อนุมัติและผ่าน) · ก่อนกด approve ให้ดูว่า run ไหนเป็น head ของ `main`

สถานะ 2026-09-14 (**#39** `ci.2`): §2 กติกา 4 ข้อและ §4 ทำจริงแล้วใน
`.github/workflows/flutter.yml` / `server.yml` — job `changes` (`dorny/paths-filter@v4`,
ทำงานเฉพาะ `pull_request`, มี `permissions: pull-requests: read` เพราะเรียก PR-files API) กรอง
เฉพาะ job ฝั่งของตัวเอง (`analyze-and-test`/`deps-audit`/`codegen-check` ในไฟล์แรก,
`lint`/`audit`/`unit` ในไฟล์ที่สอง) ด้วย `if: ${{ !cancelled() && (... || needs.changes.outputs.… == 'true') }}`
— `!cancelled()` จำเป็นเพราะ `needs: [changes]` เฉย ๆ จะทำให้ job ถูก skip ตามไปด้วยเมื่อ `changes`
เอง skip (ทุก push); `integration` (ถือ cross-tenant isolation test ใน `test/security.e2e-spec.ts`)
ไม่ถูกกรองเลย; `push` ขึ้น `main` ไม่มี `paths:` อีกต่อไปทั้งสองไฟล์ ทุก commit บน main จึงรันเต็มเสมอ
(ปิดช่องว่าง AC4 ของ #40 ไปด้วย). `flutter-ci-status` / `server-ci-status` ท้ายไฟล์ของตัวเอง `needs`
ทุก job รวม `changes`, ใช้ `if: always()` + loop เช็คผลตามกติกาข้อ 4 ข้างบน. concurrency group บน
`main` คีย์ด้วย SHA ไม่ใช่ ref เดียว กัน merge ถี่แล้ว run กลางถูก evict. **Branch protection บน
GitHub ตั้งแล้ว 2026-09-15** (#186) — ค่าอยู่ใน §4 ข้างล่างนี้
· **แก้ 2026-09-23:** `server.yml` มี job ที่สี่ที่กรองตาม `changes` แล้ว คือ **`nginx-check`** (`nginx -t`, #270 —
`.github/workflows/server.yml:145`) และอยู่ใน `needs:` ของทั้ง `build-image` และ `server-ci-status` · job ปล่อยของ
(`build-image`, `build-web`) ก็อยู่ใน `needs:` ของ status job ด้วย (skip บน PR = ผ่าน · **แก้ 2026-10-13:** บน PR ทั้งสองรันแบบ build-only ไม่ push — server: build + smoke · web: build + smoke + Trivy image scan — และแดง = status แดง, §2c) · trigger `push` จำกัด
`branches: [main]` ทั้งสองไฟล์ (push ไป branch อื่นไม่รัน — PR เป็นตัวรัน)
· **แก้ 2026-12-29 (เจ้าของตัดสิน):** ด่านจริงคือ `main` (PR เข้า `main` และ push ขึ้น `main` = รันทุก job) ส่วน `develop` รันเฉพาะชุดเร็ว ~5 นาที
ตาม path ที่แก้ และ push ขึ้น `develop` ไม่รันซ้ำเมื่อ tree ตรงกับที่ PR ผ่านแล้ว · ตัดสินที่เดียวใน `deploy/scripts/ci-plan.sh` (แทน `dorny/paths-filter`;
path ที่ไม่มีกฎ = รันทั้งหมด) · `analyze-and-test` แยกเป็น `analyze` + `test` (4 runner) + `coverage` · status job ใช้ `deploy/scripts/ci-status.sh`:
`skipped` ผ่านเฉพาะ job ที่ไม่ได้อยู่ในแผน · ข้อความข้างบน/ใน §2 ที่ว่า job ใดรัน "ทุก PR" หรือ "ทุก push" ใช้กับ `main` เท่านั้น ยกเว้น `secrets` กับ `sast`
(รายละเอียดทั้งหมด: `docs/rules/ci-cd-deploy.md`)

---

## 1. แผนที่ 7 บล็อก (ตารางบนสไลด์ ↔ ของจริงใน repo)

| บล็อก | เครื่องมือ | อยู่ที่ไหนใน repo | สถานะ |
|---|---|---|---|
| Code & SCM | Git / GitHub | repo นี้ · branch protection บน `main` (§4) | มี / protection ตั้งแล้ว 2026-09-15 (#186) |
| Build & Test (CI) | GitHub Actions · vitest (server) · `flutter test` (client) | `.github/workflows/server.yml`, `flutter.yml` | ✅ |
| Security Scan | Trivy (fs + config + **image**) · `pnpm audit` · OSV-Scanner · gitleaks · **Semgrep (SAST)** · ansible-lint | job `audit`, `deps-audit`, `secrets`, `sast`, `ci-guards` และ scan ใน job build image | fs ✅ · image ฝั่ง server: PR #70 (#61) · SAST: job `sast` 2026-10-13 (§2c) · **2026-10-13 (release เข้า `main` `21ad935` ผ่าน PR #727 เมื่อ 2026-10-17):** config scan ของ `deploy/web.Dockerfile` ใน `audit` · image web scan ใน `build-web` ทั้ง PR และ release · ansible-lint (profile `production`) ใน `ci-guards` (§2c) |
| Package / Storage | Docker + **GHCR** (public) | job build image ทั้งสอง workflow → `ghcr.io/nuimanlp/srisurart-pos-server`, `…-web` | server: PR #70 (#61, tarball artefact ถูกยกเลิก) · web: PR #69 (#62) |
| Config & Deploy (CD) | **Ansible** — รันโดย self-hosted runner บน VM (local, addendum ADR-0013 2026-09-15) · มือ: ผ่าน SSH | `deploy/ansible/`, `.github/workflows/deploy.yml` | playbook ✅ · workflow มีแล้ว (#67) · required reviewer `NuimanLP` บน `demo` เปิดแล้ว (#366) · ~~**แก้ 2026-09-23:** runner ยังไม่ติดตั้ง (0 runner) — ยังไม่เคย deploy ถึง VM~~ **แก้ 2026-09-30:** runner `mob04-demo` online · deploy จริงครั้งแรก `e50f4fa` ถึง VM (ดูสถานะด้านบน) · rollback ยังไม่พิสูจน์ (**แก้ 2026-09-30 เย็น:** พิสูจน์แล้วทั้งแบบ dispatch `36687687309` และอัตโนมัติ `36720675552` — #67 ปิด 15/15) · ~~`pull` จาก `ghcr.io` บน VM ถูก FortiGate ตัด~~ คลี่คลาย 2026-09-29 (`docker pull` SHA เต็มจาก `mob04` สำเร็จ) |
| KV Storage | **etcd** | service ใน compose + `RuntimeConfigService` ฝั่ง NestJS | ✅ service etcd + auth (#64) · `RuntimeConfigService` merge มาก่อนแล้ว (#66, PR #109; watch แก้ใน #120, PR #129) · **แก้ 2026-09-23:** บน `mob04` auth ของ etcd **ยังไม่เคยเปิด** (#365 เปิดอยู่ — §7 runbook แถว etcd, §8) |
| Monitoring & Operate | **Node Exporter + Prometheus + Grafana (Monitoring)** · alert: Grafana alerting + **Gatus** → Discord (2026-10-13, §10.5) | `deploy/compose/monitoring.yml`, `deploy/prometheus/`, `deploy/grafana/`, `deploy/gatus/` | overlay #63 `ops.1` · ต่อเข้า `deploy/ansible/deploy.yml` แล้วใน #121 `ops.5` (ยังไม่ได้รันจริงบน VM) · ปฏิเสธ Wazuh/ELK เพราะกิน RAM 4–5 GB เกินงบ 6 GB |

**สิ่งที่ตั้งใจไม่ทำ:** Jenkins (มีเครื่องยนต์อยู่แล้ว), Kubernetes (VM เดียว), Wazuh / ELK (กิน RAM 4–5 GB ชนเพดาน VM 6 GB), Alertmanager,
exporter ของ Postgres/Redis, image signing, WAF, ~~DB backup อัตโนมัติ (ADR-0005 มี export job)~~,
~~เลือก production host (ครบกำหนดก่อน `q4`)~~
· **แก้ 2026-09-23:** สองข้อที่ขีดทิ้งล้าสมัยแล้ว — DB backup รายวันมีแล้ว (`deploy/scripts/backup-db.sh` + cron 03:00 ที่
`provision.yml` ตั้งให้ user `deploy`, Slice 23 / #288, #346 — `deploy/ansible/provision.yml:187`) แต่ **ยังไม่ออกนอก VM** (§7a) — **แก้ 2026-10-21:** ตั้งแต่ 2026-10-18 PC ของ owner ดึงออกไปทุกวัน (เฉพาะตอน PC เปิด, §7a.1) ·
production host เคาะแล้ว = `mob04` ตัวเดียว (#242, ADR-0013 addendum 2026-09-15 รอบ 2)

---

## 2. ภาพรวมการไหลของ commit

```mermaid
flowchart LR
  PR[pull request] --> CH[changes: ไฟล์ไหนเปลี่ยน]
  CH -->|frontend/**| F[analyze · test · codegen · OSV]
  CH -->|server/**| S[lint · audit · unit · nginx-check]
  CH -->|ทุก PR| I[integration<br/>Postgres + Redis จริง<br/>+ test อ่านข้ามร้าน]
  F --> FS[flutter-ci-status]
  S --> SS[server-ci-status]
  I --> SS
  FS & SS -->|required checks| DV[merge → develop]
  DV --> DR[push develop: ทั้งสอง workflow รัน test เต็ม<br/>ไม่ build/push image ไม่ deploy]
  DV -->|PR develop → main| M[merge → main]
  M --> R1[server.yml ทั้งไฟล์<br/>build → Trivy image → push GHCR]
  M --> R2[flutter.yml ทั้งไฟล์<br/>build web → push GHCR]
  R1 & R2 -->|workflow_run สำเร็จทั้งคู่<br/>tag SHA ครบ 2 image| RS[deploy.yml: resolve<br/>GitHub-hosted]
  RS --> AP{{environment demo<br/>รอ NuimanLP approve}}
  AP --> D[deploy.yml: deploy<br/>self-hosted runner → pos-deploy → Ansible local]
  D --> V[pull → migrate → rolling restart → /health/ready]
```

> **แก้ 2026-09-23:** เพิ่ม `nginx-check` (#270) และด่านอนุมัติของ environment `demo` (#366) ลงในภาพ ·
> ขั้น `D`/`V` เกิดขึ้นจริงครั้งแรก 2026-09-30 (runner `mob04-demo`, deploy `e50f4fa` — ดูต้นไฟล์; เดิม 2026-09-23 ไม่มี runner ลงทะเบียน) · ~~`pull` จาก `ghcr.io` บน VM
> ถูก FortiGate ตัด~~ คลี่คลาย 2026-09-29 · ภาพนี้คือ pipeline ที่ออกแบบและ merge แล้ว ไม่ใช่ของที่ทำงานอยู่ครบทั้งเส้น

กติกา 4 ข้อที่ทำให้ภาพนี้ไม่ค้าง (ที่มา: #39, #40 AC4, scrutinize 2026-09-10):

1. **`paths:` ใช้กับ `pull_request` เท่านั้น และกรอง*ภายใน* workflow** (job `changes` +
   `if:` ราย job) ไม่ใช่ที่ระดับ trigger — PR ที่แตะแค่ `server/` จึงยังได้ `flutter-ci-status` สีเขียว
   (job ฝั่ง Flutter ถูก *skip* ไม่ใช่ *ไม่รัน*) ไม่งั้น required check ค้างตลอดกาล
2. **`push` ขึ้น `main` และ `develop` กรองแค่ "docs ล้วน" (2026-10-01; `develop` เพิ่ม 2026-10-07)** —
   commit ที่มี code รันทั้งสอง workflow เต็ม บน `main` จึงได้ image ครบ 2 ตัวสำหรับ SHA เดียวเสมอ (= 1 release)
   และ job ปล่อยของใช้ `needs:` ธรรมดาได้. **บน `develop` รัน test/audit/integration/`secrets` ครบเหมือนกัน
   แต่ไม่ push image ขึ้น GHCR** — `build-image`/`build-web` มี `if:` เป็น `github.ref == 'refs/heads/main'`
   (`build-web` ยอมให้ `workflow_dispatch` ด้วย แต่ได้แค่ tag SHA ของ web — ไม่มี server image คู่กัน
   `resolve` จึงไม่มีทาง deploy) และ `deploy.yml` ฟังแค่ `workflow_run` ของ `main` (`branches: [main]` + `if:` ของ job
   `resolve`/`deploy` เช็ค `workflow_run.head_branch == 'main'` — ตัวนี้คือประตูจริง เพราะ commit ของ `develop`
   ที่ merge เข้า `main` แล้วก็ผ่าน `merge-base --is-ancestor origin/main` ได้). เหตุผล: PR สองอันที่เขียวเดี่ยว ๆ
   อาจแดงเมื่อรวมกัน — head ของ `develop` ต้องมีผล CI เต็มเสมอ. `concurrency.group` ของ push ทั้งสอง branch
   คือ `<ref>-<sha>` และไม่ cancel กัน (run ที่ถูก cancel ทำให้ status job แดงบน commit นั้น) · merge commit
   ของ `develop → main` เป็น SHA ใหม่บน ref อื่น จึงไม่ชนกลุ่มกัน.
   แต่ถ้าช่วง `before..sha` เปลี่ยนแค่ `*.md` หรือ `docs/**` (ยกเว้น `docs/Backend_design/fixtures/**` และ `docs/ai-form-fill/**` ที่ test
   อ่าน) — `deploy/scripts/push-changes-kind.sh` ใน job `changes` ตอบ `code=false` → job test/audit/
   integration/`build-image`/`build-web` ถูก skip, **ไม่มี image ของ SHA นั้น**, `deploy.yml` `resolve` เจอ
   `images_ready=false` แล้วจบเอง → job `deploy` (ที่ติด environment `demo`) ไม่ถูกเข้า ไม่มี "Waiting for review"
   · ไฟล์อื่นทุกชนิด (รวม `.yml`, `.json` นอก docs) นับเป็น code · `before` เป็นศูนย์/หาไม่เจอ/diff พัง = รันทั้งหมด ·
   `workflow_dispatch` ไม่กรอง · `secrets` (gitleaks) รันทุกครั้งและ status job ยังรายงานเขียวเสมอ
   · VM อยู่ที่ SHA ของ code ล่าสุด ไม่ใช่ head ของ `main` · ถ้า docs commit ตามหลัง code commit ทันที `resolve` ของ
   code commit จะดูช่วงระหว่าง SHA นั้นกับ head ด้วยสคริปต์เดียวกัน: docs ล้วน = ยัง deploy SHA นั้น, มี code = ข้าม
   ("main has moved on") เหมือนเดิม
3. **job `integration` รันทุก PR ไม่ดู path** — เป็น job ที่ถือ test อ่านข้ามร้าน (กติกา multi-tenant ข้อ 6
   ใน `03_ARCHITECTURE §5`) ~90 วินาที
4. **status job ชื่อไม่ซ้ำกัน** (`flutter-ci-status`, `server-ci-status`) ใช้ `if: always()`
   บวกกับ loop เช็ค `needs.<job>.result` ของทุก job ใน `needs:` (รวม `changes` เอง) แบบ explicit —
   ผ่านเฉพาะ `success`/`skipped`, อย่างอื่น (`failure`, `cancelled`) คือ `exit 1`. **`always()` ปลอดภัย
   ก็ต่อเมื่อมี loop เช็คผลแบบนี้คู่กันเท่านั้น** — `always()` เฉย ๆ (ไม่เช็คผล) คือเขียวปลอมที่ข้อนี้เตือน
   เดิม เพราะ status job จะรันและ "ผ่าน" แม้ job ที่มันพึ่งพาถูก cancel หรือ fail ก็ตาม. เหตุผลที่ต้องเป็น
   `always()` ไม่ใช่ `!cancelled()`: ถ้า workflow run ทั้งอันถูก cancel (เช่น PR push ซ้อนกันแล้ว
   concurrency evict run เดิม) `!cancelled()` จะทำให้ status job เอง**ถูก skip** ไม่ใช่รันแล้วรายงาน
   fail — และ required check ที่ "ถูก skip" GitHub นับเป็นผ่าน (เขียวปลอมอีกแบบหนึ่ง) `always()` การันตี
   ว่า status job รันจริงเสมอ แล้วให้ loop เป็นคนตัดสินสีแทน

### 2a. Secret scan — gitleaks (2026-10-01)

job `secrets` ใน `server.yml` รัน **gitleaks** (binary release pin เวอร์ชัน + ตรวจ sha256, ไม่ใช้
`gitleaks-action`) ทุก PR/push **ไม่ดู path** และ `server-ci-status` ต้องการผล `success` เท่านั้น
(`skipped` ไม่นับผ่าน) · `build-image` ก็รอมันด้วย. สแกนเฉพาะ commit ที่ event นั้นเพิ่ม (PR:
`base..head`, push: `before..sha`; `workflow_dispatch` = ทั้ง history) ด้วย `-v --redact` (ล้มแล้วบอก
file/line/rule/fingerprint แต่ค่าถูกปิด). ประวัติทั้งหมด
ถูกสแกนและคัดแยกครั้งเดียว 2026-10-01 — ไม่พบ secret จริง. allowlist อยู่ 2 ที่: `.gitleaks.toml`
(pattern ของ placeholder ใน test/dev) และ `.gitleaksignore` (fingerprint ที่ review แล้ว ผูกกับ commit).
**ห้าม allowlist secret จริง — ให้ rotate แทน** (history ไม่ rewrite).

- **บน PR, CI อ่านสองไฟล์นี้จาก commit ของ base ไม่ใช่จาก PR** (ไม่มีไฟล์บน base = กฎ default
  ไม่มี ignore) — PR จึง allowlist secret ของตัวเองไม่ได้ และ **การแก้ allowlist มีผลหลัง merge เท่านั้น**:
  PR ที่ต้องเพิ่ม allowlist ให้ placeholder ใหม่ของตัวเองจะแดงจนกว่าจะแยก PR allowlist ไป merge ก่อน.
- event ที่ไม่ใช่ PR อ่าน config จาก commit ที่ถูกสแกนเอง: push (`server.yml` trigger push เฉพาะ `main`
  = ของที่ merge แล้ว) และ `workflow_dispatch` บน branch อื่น = ใช้ config ของ head ของ branch นั้น
  (ไม่ใช่ของ `main`) — ผลของ dispatch บน branch ที่ไม่ใช่ `main` จึงไม่ใช่หลักฐานว่า allowlist ผ่าน review.
- comment `gitleaks:allow` ใน code **ไม่มีผล** (`--ignore-gitleaks-allow`).
- ข้อจำกัดที่รู้อยู่: push ที่ `before` เป็นศูนย์/หาไม่เจอ (เช่น force-push) จะสแกนทั้ง history ·
  บน PR สแกนเฉพาะ commit ใน `base..head` ด้วย `git log -p` ซึ่งไม่แสดง diff ของ merge commit —
  ของที่เข้ามาตอนแก้ conflict ใน merge commit จึงไม่ถูกสแกนบน PR (push ขึ้น `main` ก็เช่นกัน) ·
  ถ้าเปิด merge queue เมื่อไร ต้องเพิ่ม trigger `merge_group` ให้ `server.yml` ไม่งั้น required check ค้าง.

### 2b. Android APK — workflow มือกด (`android-apk.yml`)

`.github/workflows/android-apk.yml` เป็น `workflow_dispatch` อย่างเดียว (ไม่ใช่ required check, push ธรรมดาไม่ปล่อยอะไร) และ job รันเฉพาะเมื่อกดบน `main`:

- build APK **ตัวเดียว** = รุ่น API (`USE_API_WRITES=true`, `API_BASE_URL=https://172.30.58.20` = `mob04`) · **ไม่มี** APK ออฟไลน์ล้วนจาก `main` เพราะบน `main` `useApiRepositories` ค่าเริ่มต้นเป็น true
- เซ็นด้วย secret `ANDROID_KEYSTORE_B64` (กุญแจถาวร → รุ่นใหม่ติดตั้งทับรุ่นเก่าได้) · ล้มทันทีถ้า secret ว่าง · ผู้ถือ secret ต้องเก็บ keystore สำรองส่วนตัวเอง **ห้าม commit** (หายแล้วติดตั้งทับไม่ได้)
- ปล่อยเป็น prerelease `apk-<sha7>` พร้อมไฟล์ `srisurart-pos-<sha7>.apk` · ล้มถ้า release ชื่อนั้นมีอยู่แล้ว (ลบก่อน หรือ build commit ที่ใหม่กว่า)
- แอปต้องมี `INTERNET` permission (เพิ่มแล้ว) และเครื่องต้องอยู่ในเครือข่ายคณะ/VPN · จะต่อ `mob04` ได้ก็ต่อเมื่อ PR #552 (ดู §5 TLS) deploy แล้วและ CA cert ถูก commit ที่ `frontend/assets/certs/pos-ca.crt` — ก่อนนั้นแอปต่อเซิร์ฟเวอร์ไม่ได้
- ขั้นตอนสำหรับคนใช้: `docs/tutorial/VM-dploy-full-stack-tutorial.md` §6.7

### 2c. Quality gates (2026-10-03, PR #579 / #581 / #582)

| ด่าน | job | จับอะไร | ผ่านยังไง |
|---|---|---|---|
| silent-failure guard | Flutter `test` (`frontend/test/silent_failure_guard_test.dart`) | `await` ที่**เขียน**ผ่าน repo/cubit ใน `lib/presentation/` โดยไม่มี `try` ที่ catch-all แล้วแสดง error (SnackBar/dialog/`setState`/`emit`/`_warn`/rethrow) — ปุ่มที่ "กดแล้วเงียบ" | ห่อด้วย catch ที่แสดงผล · method ที่เป็นการอ่านเพิ่มใน `_readPrefixes` · error ที่ caller จัดการเองใส่ `_allowlist` พร้อมเหตุผล (entry ที่ไม่ match อะไรแล้วทำให้ test ล้ม) · เป็น heuristic เชิงข้อความ — ข้อจำกัดอยู่หัวไฟล์ |
| lint เข้มขึ้น | Flutter `dart analyze --fatal-infos` (มีมาแต่เดิม) | #579 เปิด `unawaited_futures`, `avoid_void_async` ใน `frontend/analysis_options.yaml` (`discarded_futures` ปิดโดยตั้งใจ) | แก้ตาม lint |
| coverage ratchet (Flutter) | `tool/coverage_check.sh` ↔ `frontend/coverage_baseline.txt` (จำนวนเต็ม %, ไม่นับ `*.g.dart`) | line coverage ต่ำกว่า baseline | baseline **ขึ้นอย่างเดียว** — ยกด้วยมือเมื่อ coverage โตครบ 1 จุด ห้ามลดเพื่อให้เขียว |
| coverage ratchet (server) | `unit` → `pnpm test:coverage` + `server/scripts/check-coverage.mjs` ↔ `server/coverage-baseline.json` (`lines`) | line coverage ของ `src/` ต่ำกว่า floor | เหมือนกัน — ยกได้ ห้ามลด |
| client↔server request contract | Flutter: `frontend/test/contract/client_requests_contract_test.dart` · server `integration`: `server/test/client-request-fixtures.e2e-spec.ts` | client ส่ง method/path/body/`Idempotency-Key` ไม่ตรง fixture ใน `docs/Backend_design/fixtures/client-requests/` · server ตอบ 400/5xx/ไม่มี route กับ fixture | เปลี่ยน request โดยตั้งใจ → `UPDATE_CLIENT_REQUEST_FIXTURES=1 flutter test test/contract/client_requests_contract_test.dart` แล้ว commit fixture · `flutter.yml` ดู path นี้ด้วย (#582) |
| migrations append-only | `ci-guards` (`deploy/scripts/check-migrations-immutable.sh`, เทียบ merge-base ของ PR) | แก้/ลบ/rename migration ที่มีอยู่บน base | แก้ของที่ ship แล้ว = migration **ใหม่** |
| actionlint + shellcheck | `ci-guards` (binary pin + sha256) | workflow ผิด · shell ใน `run:` และ `deploy/scripts/**/*.sh` | ปิดเฉพาะจุดด้วย `# shellcheck disable=SCxxxx` + เหตุผล |
| zizmor (2026-12-29) | `ci-guards` (offline, binary pin + sha256) · online ทุกอาทิตย์ใน `weekly.yml` | action ที่ไม่ pin ด้วย SHA · token ค้างจาก checkout · `${{ }}` ใน `run:` · trigger อันตราย · (online) version ที่มี advisory | แก้ workflow · ถ้าผิดจริงใส่ `# zizmor: ignore[rule]` + เหตุผลตรงจุด |
| schema ใหม่ + โค้ดเก่า (2026-12-29) | `schema-rollback` (`deploy/scripts/test/old-code-new-schema.sh`) เมื่อ migration ต่างจาก release ที่รันอยู่ | migration ที่ทำให้ rollback ไม่ได้ (NOT NULL ไม่มี default, ลบ/เปลี่ยนชื่อ column) | แยกเป็นสอง release · หรือขยับ `ROLLBACK_FLOOR` โดยตั้งใจ |
| ทดสอบในเบราว์เซอร์จริง (2026-12-29) | `e2e` ใน `flutter.yml` (`frontend/e2e/`, Playwright, Chromium บังคับ · WebKit รายงานอย่างเดียว) | ขาย/คืนของ/เซิร์ฟเวอร์ดับ/ราคาเก่า/ข้อมูลมาช้า ที่พังเมื่อประกอบทุกส่วนเข้าด้วยกัน | แก้ที่ client หรือ server · ถ้าเปลี่ยนคำบนจอ แก้ `frontend/e2e/app.mjs` |
| งบขนาด web (2026-12-29) | `web-bundle` (`frontend/tool/web_budget.mjs`) | โหลดครั้งแรก/`main.dart.js`/ฟอนต์ไอคอนโตเกินงบ · path ใน precache ของ `sw.js` ที่ไม่มีไฟล์จริง | ลดขนาด หรือยกงบใน PR เดียวกันพร้อมเหตุผล |
| SAST — Semgrep (2026-10-13) | `sast` ใน `server.yml` — **ไม่ดู path** (เหมือน `secrets`), `server-ci-status` ต้องการ `success` และ `build-image` รอมัน · engine = image `semgrep/semgrep:1.178.0@sha256:32e45999…` (`--metrics=off`) · กฎ = `semgrep/semgrep-rules` ที่ commit `a84ff9cc` เฉพาะโฟลเดอร์ `typescript/`, `javascript/`, `dockerfile/`, `yaml/github-actions/`, `yaml/docker-compose/security/`, `generic/nginx/security/` (ไม่มี `p/secrets` — gitleaks ทำแล้ว) | ผลระดับ **ERROR** ใด ๆ = ล้ม · WARNING/INFO ไปที่ SARIF (code scanning, category `semgrep`) เท่านั้น ไม่ตัดสิน · comment `nosemgrep` ที่ไม่มีรูป `nosemgrep: rule-id -- reason` = ล้ม | แก้ code จริง · false positive ปิดเฉพาะจุดด้วย `nosemgrep: rule-id -- reason` · `.semgrepignore` มีแต่ของ vendored/generated, อยู่ได้ที่ root เท่านั้น (Semgrep อ่าน `.semgrepignore` ในโฟลเดอร์ย่อยด้วย — มีไฟล์ซ้อน = ล้ม) และบน PR อ่านจาก **base** (เหมือน allowlist ของ gitleaks — แก้แล้วมีผลหลัง merge) · bump image + commit กฎด้วยมือ แต่ละตัวอายุ ≥ 2 สัปดาห์ · triage ครั้งแรก 2026-10-13: ERROR 3 จุด (`run-shell-injection`: `${{ github.ref }}` ใน `run:` ของ `flutter.yml`/`server.yml`) แก้เป็น `$GITHUB_REF` — ไม่มี suppression |
| action ของ third-party pin ด้วย commit SHA (2026-10-13) | ทุก workflow (`aquasecurity/trivy-action` + binary trivy `version: v0.76.1`, `docker/login-action`, `docker/setup-buildx-action`, `subosito/flutter-action`, `google/osv-scanner-action`, `github/codeql-action/upload-sarif`) | tag ที่ถูกย้ายไปชี้ code อื่น (เช่นเหตุ trivy-action 2026-03-19, CVE-2026-33634) | bump = resolve tag → commit SHA ใหม่ด้วย `gh api repos/<owner>/<repo>/commits/<tag> --jq .sha` แล้วแก้ทั้ง SHA และ comment `# vX` · action ของ `actions/*` (first-party) ยังใช้ tag |
| ansible-lint (2026-10-13) | `ci-guards`, `working-directory: deploy/ansible` · `deploy/ansible/.ansible-lint` = `profile: production`, `offline: true` · ติดตั้งจาก `deploy/ansible/lint-requirements.txt` (`pip --require-hashes --no-deps --only-binary :all:`, ansible-lint 26.9.0 / ansible-core 2.21.4 — เก่ากว่า 2 สัปดาห์) + `ansible.posix` 2.2.2 จาก tarball ของ Galaxy เทียบ sha256 | playbook ทุกไฟล์ใน `deploy/ansible/` (ไม่ระบุไฟล์ — playbook ใหม่ถูก lint เอง) | แก้ที่ playbook จริง · ที่แก้ไม่ได้อย่างมีเหตุผล: `# noqa: <rule> <เหตุผล>` บนบรรทัดนั้น · **ไม่มี `skip_list`/`warn_list`** · ⚠️ การแก้ lint ใน `deploy.yml` พิสูจน์ได้ด้วย deploy จริง + `.current_sha` เท่านั้น (ไม่ใช่ CI, ไม่ใช่ `--check`) |
| Trivy config — web Dockerfile (2026-10-13) | `audit` (`scan-type: config`, `scan-ref: deploy/web.Dockerfile`, HIGH/CRITICAL, trivy binary pin `v0.76.1`, action pin ด้วย SHA) | misconfiguration ของ Dockerfile web (scan `fs` ของ `server/` ไม่เห็นไฟล์นี้) · Compose ไม่ถูก scan เพราะ Trivy ไม่มี check สำหรับ Compose | แก้ Dockerfile · DS-0002 (รันเป็น root): `USER 65534:65534` ใน image **แต่** `web-sync` ใน `vm.override.yml` ตั้ง `user: "0:0"` ชัด ๆ (เขียน volume `web` ที่ไฟล์เป็นของ root) — deploy **ยังไม่ rootless**, ไม่อ้างว่า harden · ห้าม `.trivyignore` |
| Trivy image — web (2026-10-13) | `build-web` ใน `flutter.yml` — รันบน PR ที่แตะ `frontend/**` หรือ `deploy/web.Dockerfile` ด้วย (build + smoke + scan, **ไม่ upload/login/push**) และบน `main`/dispatch ก่อน push | CVE HIGH/CRITICAL ที่แก้ได้ใน image web | bump digest ของ busybox · ⚠️ busybox ไม่มีฐานข้อมูล package → Trivy แทบไม่มี OS package ให้เทียบ CVE — gate นี้ครอบคลุมจริงเมื่อ base เปลี่ยนเป็น distro · ⚠️ ที่ scan คือ image **linux/amd64** ที่ `docker build` ใน job · ตัวที่ push เป็น buildx build ใหม่ของ Dockerfile เดียวกัน (COPY อย่างเดียว) — ครึ่ง **arm64 ไม่ถูก scan** |
| Trivy — image ที่เราไม่ได้ build (2026-12-29) | `image-scan` ใน `server.yml` (**ทางไป `main` เท่านั้น**) และ `weekly.yml` · `deploy/scripts/scan-images.sh` อ่าน image ที่ pin ไว้ใน `server/docker-compose.yml` + `deploy/compose/monitoring.yml` แบบ arm64 | CVE HIGH/CRITICAL ที่มีตัวแก้ใน nginx, postgres, redis, etcd, Prometheus, Grafana ฯลฯ ที่ยังไม่มีใครเขียนเหตุผลไว้ | bump digest · หรือถ้าช่องโหว่นั้นมาไม่ถึงเรา เขียนหนึ่งบรรทัดใน `deploy/image-findings.txt` (image, CVE, package, วันที่ต้องดูใหม่, เหตุผล) — CRITICAL ต้องระบุ id เสมอ · เลยวันที่แล้วแดงใน `weekly.yml` เท่านั้น ไม่ขวางการปล่อย · ⚠️ ตัว server ของ postgres/redis ถูก compile ใน image จึงไม่มี package ให้ Trivy เห็น — job แจ้ง (notice) เมื่อ tag มี build ใหม่กว่า |

`ci-guards` บน PR รันเมื่อ `.github/workflows/**`, `deploy/scripts/**`, `deploy/ansible/**` หรือ `server/src/db/migrations/**` เปลี่ยน · บน push ขึ้น `main` รันทุก commit ที่มี code (ข้ามเฉพาะ docs ล้วน — กติกาข้อ 2) และขั้นเทียบ migration ข้ามไปเพราะไม่มี base ให้เทียบ · `workflow_dispatch` รันเสมอ · `server-ci-status` ต้องการผลของมัน.
✅ **ปิดแล้ว 2026-12-29** (`deploy/scripts/ci-plan.sh`) — เดิม: filter `frontend` ของ `flutter.yml` ดู `fixtures/client-requests/**` แต่**ไม่ดู** `docs/Backend_design/fixtures/drawer-cash/**` (อ่านโดย `frontend/test/drawer_cash_out_limit_test.dart`) — PR ที่แก้แค่ fixture นั้นไม่รัน `flutter test` (ฝั่ง server ยังรันเพราะ `integration` รันทุก PR).
🔴 **PR สองตัวที่เขียวแยกกันอาจแดงเมื่อ merge คู่กัน (2026-10-03):** #579 (guard) กับ #580 (เรียก `shiftsRepo.drawerCash` ใน `closing_report.dart`) merge ห่างกัน ~30 วินาที → Flutter CI บน `main` แดงที่ `2411ebf`/`a8a8080` เพราะ guard นับ `drawerCash` เป็นการเขียน — แก้โดย #582 (เพิ่ม `drawerCash` ใน `_readPrefixes`). หลัง merge ด่านใหม่ ให้ rebase PR ที่เปิดค้างก่อน merge

---

## 3. Release = image 2 ตัวที่ SHA เดียวกัน

| image | สร้างจาก | ข้างใน | tag |
|---|---|---|---|
| `ghcr.io/nuimanlp/srisurart-pos-server` | `server/Dockerfile` (job build image ใน `server.yml`) | node + `dist/` + prod deps — **ไม่มี npm/npx** | `<sha>`, `main` (manifest list 2 arch) · `<sha>-amd64`, `<sha>-arm64` (ต่อ arch) |
| `ghcr.io/nuimanlp/srisurart-pos-web` | `deploy/web.Dockerfile` (ต่อจาก build web ใน `flutter.yml`) | **ไฟล์ static อย่างเดียว** ที่ `/web` (ไม่มี nginx ไม่มี conf) | `<sha>`, `main` (manifest list 2 arch) |

* **Multi-arch (2026-10-13):** tag `<sha>` และ `main` ของทั้งสอง image เป็น **manifest list (`linux/amd64` + `linux/arm64`)**
  เพื่อให้ Raspberry Pi 5 (Ubuntu arm64) รัน stack เดียวกันได้ — `docker pull` เลือก arch ของเครื่องเอง **`mob04` (amd64) จึง
  deploy เหมือนเดิมทุกอย่าง** (Ansible / `deploy.yml` / `.env` ไม่ต้องแก้) · release ก่อนหน้านี้เป็น image เดี่ยว = amd64 อย่างเดียว
  * **server:** `build-image` เป็น matrix 2 ขา — `amd64` บน `ubuntu-latest`, `arm64` บน `ubuntu-24.04-arm` (build แบบ native ไม่ใช้
    QEMU) · แต่ละขา build → smoke (ตรวจ arch ของ image ด้วย) → sharp check → Trivy → push **เฉพาะ `<sha>-<arch>`** · sharp check:
    ขา amd64 ยังเป็น `qemu-x86_64 -cpu qemu64` เดิม (CPU ของ `mob04`) · ขา arm64 รันใต้ `qemu-aarch64 -cpu cortex-a76` (CPU ของ Pi 5 —
    CPU ของ runner ใหม่กว่า Pi เหมือนบทเรียน qemu64) · จากนั้น job **`publish-image`** สร้าง `<sha>` + `main` ด้วย
    `docker buildx imagetools create` จากสอง tag ต่อ arch (ไม่ build ใหม่ — amd64 ใน list คือ image เดียวกับที่ขา amd64 ทดสอบ) แล้ว
    `imagetools inspect` ยืนยันว่ามีครบทั้งสอง platform · `<sha>`/`main` เกิดเฉพาะ push บน `main` เท่านั้น ·
    `server-ci-status` แดงถ้า `publish-image` ไม่ได้รันบน push โค้ดเข้า `main` (กับดัก #184: ไม่มี `<sha>` = Deploy ข้ามแต่เขียว)
  * **PR ที่แตะ `server/`** (ตาม filter `server` ของ job `changes`; `ci-guards` ที่ถูก skip บน PR ยอมรับได้) รันสองขานี้ด้วย (build + smoke + sharp check, **ไม่มี Trivy/login/push**) → PR พิสูจน์เองว่า image ยัง build
    และรันได้ทั้งสอง arch ก่อนถึง `main`
  * **web:** build + smoke ในเครื่อง runner (amd64) เหมือนเดิม แล้ว push ด้วย
    `docker buildx build --platform linux/amd64,linux/arm64 --provenance=false --sbom=false` (Dockerfile มีแค่ `COPY` บน busybox
    ที่ pin digest แบบ multi-arch — ไม่ต้องใช้ QEMU) แล้ว inspect ยืนยันทั้งสอง platform · dispatch ยัง push แค่ `<sha>` ของ web
  * **ไม่มี provenance/SBOM attestation** ใน tag ที่ push — list จึงมีแค่สอง image
  * **`deploy/scripts/verify-ghcr-tags.sh <sha> [linux/amd64|linux/arm64]`:** ไม่ใส่ argument ที่สอง = พฤติกรรมเดิมทุกอย่าง
    (ที่ `deploy.yml` ใช้อยู่) · ใส่ platform = tag ต้องมี image ของ platform นั้นด้วย (`linux/arm64/v8` นับเป็น `linux/arm64`,
    entry `unknown/unknown` ของ attestation ไม่นับ, image เดี่ยวรุ่นเก่า = `linux/amd64` เท่านั้น) · มี tag แต่ไม่มี platform →
    ข้อความแยก + **exit 2** (รอไปก็ไม่มีเพิ่ม) · Accept header รับทั้ง OCI index และ Docker manifest list แล้ว · test:
    `deploy/scripts/test/verify-ghcr-tags.test.sh` (stub curl, รันใน `nginx-check`) · `deploy.yml` **ยังไม่ส่ง platform** —
    เลื่อนไปจนกว่า Pi จะเป็นเป้า deploy จริง

* **Trivy สแกน image server ก่อน push** — HIGH/CRITICAL, `ignore-unfixed: true`, `exit-code 1` →
  ไม่ผ่านไม่ push · ทำให้ผ่านได้ด้วย (1) `rm -rf` npm ใน runtime stage **ก่อน** `USER node`
  (2) pin base image ด้วย digest (3) `apk upgrade --no-cache` ใน runtime stage สำหรับ CVE ของ alpine เอง
  (openssl) — reproducibility มาจาก digest pin ไม่ใช่จากการไม่อัปเดต · **ไม่มี `.trivyignore`**
  (ปิดข้อ image-scan ของ #44)
* runtime ไม่มีอะไรเรียก npm อยู่แล้ว: CMD และทุก `command:` ใน compose เป็น `node dist/…`,
  healthcheck ใช้ `wget`, corepack อยู่แค่ stage `deps`
* **`GIT_SHA` ถูกอบเข้า image server (#443, 2026-10-03):** `build-image` สั่ง
  `docker build --build-arg GIT_SHA=$GITHUB_SHA` และ `server/Dockerfile` ตั้ง `ENV GIT_SHA` ไว้ท้าย runtime stage
  → `GET /api/v1/platform/system` ตอบ `gitSha` ได้ (container มองไม่เห็น `/opt/pos/.current_sha` ของ VM) ·
  ค่าอยู่ใน image ที่ tag ด้วย SHA เดียวกัน จึง**ไม่ต้องแก้ Ansible/`.env`/`provision.yml`** และ rollback (รัน tag เก่า)
  ก็รายงาน SHA เก่าตามจริง · image ที่ build เองในเครื่องไม่มีค่า → API ตอบ `gitSha: null` (ไม่เดา) ·
  ยังใช้ `.current_sha` บน VM เป็นหลักฐานการ deploy ตามเดิม — `gitSha` บอกแค่ว่า container ที่ตอบอยู่มาจาก commit ไหน
* job ปล่อยของต้องมี `permissions: { contents: read, packages: write }` **ระดับ job** — ทั้งสอง
  workflow ประกาศ `permissions: contents: read` ระดับไฟล์ ซึ่ง*แทน* default ทั้งหมด (packages กลายเป็น none)
* **แก้ 2026-09-23 (ตรวจกับ workflow จริง):** Trivy image scan มีเฉพาะ image **server** (`server.yml:280`) — image web
  (`busybox` ที่ pin digest + ไฟล์ static, `deploy/web.Dockerfile:11`) **ไม่มี** Trivy scan ใน `flutter.yml` (**แก้ 2026-10-13:** มีแล้ว — `build-web` scan ก่อน push และรันบน PR ด้วย, §2c) · job
  `build-image` ของ server push เฉพาะ `refs/heads/main` (ตั้งแต่ 2026-10-13 PR ที่แตะ `server/` ก็ build + smoke แต่ไม่ push) แต่ `build-web` push เมื่อ `main` **หรือ `workflow_dispatch`** (`flutter.yml:184`; **แก้ 2026-10-13:** บน PR ก็รันแต่ build-only — ไม่ login/upload/push)
  — dispatch จาก branch อื่นจึง push tag `<sha>` ของ web ได้ (tag `main` push เฉพาะบน `main`) · ไม่เป็นปัญหากับ deploy เพราะ
  `resolve` รับเฉพาะ commit บน `main` และต้องมี image **ครบทั้งสอง** ที่ SHA นั้น · web image build ด้วย
  `--dart-define=USE_API_WRITES=true --dart-define=API_BASE_URL=` ตั้งแต่ #342 (`flutter.yml` ขั้น *flutter build web*) — ดู §9
* **tarball artefact เดิม (`docker save`) ถูกยกเลิก** — เหลือทางปล่อยทางเดียว · web artefact (`pos-web-<sha>`) คงไว้ให้คนโหลดดูได้
* ~~ครั้งแรกหลัง push ต้องสลับ package ทั้งสองเป็น public ด้วยมือ~~ — **ไม่ต้อง (ตรวจแล้ว 2026-09-10):**
  package ที่ `GITHUB_TOKEN` push จาก repo public จะผูกกับ repo และเป็น public ตั้งแต่ push แรก
  (pull แบบ anonymous สำเร็จทั้ง 2 image ทันทีหลัง run แรกบน main) · ถ้า repo เปลี่ยนเป็น private เมื่อไร
  package จะตามไปด้วย และ VM ต้องมี pull token — ดู §7

---

## 4. Branch protection บน `main` (บันทึกไว้ที่นี่ ไม่ใช่แค่ใน GitHub settings)

| ตั้งค่า | ค่า | เหตุผล |
|---|---|---|
| Require a pull request before merging | ✅ (approval 0 — ทีม 3 คน, ปรับได้) | ทุกการเปลี่ยนผ่าน CI |
| Required status checks | **`flutter-ci-status`, `server-ci-status`** เท่านั้น | ชื่อสองตัวนี้รายงานเสมอ (§2 ข้อ 1, 4) — **ห้าม** require job อื่นที่ถูก skip ได้ |
| Require branches up to date | ❌ | หลีกเลี่ยงการ re-run ทั้งชุดทุกครั้งที่ main ขยับ (3 คน merge ถี่) |
| Allow force pushes / deletions | ❌ | `main` เป็นแหล่งเดียวของ release |
| Secret scanning + push protection | ✅ (repo public ฟรี) | gate ที่ถูกที่สุดในระบบ |

ถ้าเพิ่ม job ใหม่ใน workflow: ให้มันเป็น `needs:` ของ status job ไม่ใช่ required check เพิ่ม

**คำสั่งตั้งค่าจริง** (ตั้งแล้ว 2026-09-15 โดย agent ตามคำสั่งเจ้าของ repo, #186 — รันซ้ำได้ ค่าเดิม) ·
ใช้ `--input` JSON เพราะ `required_pull_request_reviews=null` ของคำสั่งเดิม**ไม่บังคับ PR** ซึ่งขัดกับแถวแรกของตาราง:

```bash
gh api repos/NuimanLP/srisurart-pos-flutter/branches/main/protection \
  --method PUT -H "Accept: application/vnd.github+json" --input - <<'JSON'
{
  "required_status_checks": { "strict": false, "contexts": ["flutter-ci-status", "server-ci-status"] },
  "enforce_admins": false,
  "required_pull_request_reviews": { "required_approving_review_count": 0 },
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false
}
JSON
```

`strict=false` คือแถว "Require branches up to date" ข้างบน; `contexts` สองตัวคือแถว "Required status
checks" เท่านั้น — ห้ามเพิ่มชื่อ job อื่น (ดูเหตุผลบรรทัดบน)

**`develop` (เจ้าของโปรเจกต์ตัดสิน 2026-10-06):** PR งานทุกตัวเข้า `develop` (CI ทั้งสองไฟล์รันบน `pull_request` ทุก base
จึงได้ status job เหมือนเดิม · push ขึ้น `develop` ไม่สร้าง image ไม่ deploy) แล้ว `develop` → `main` เป็น PR เดียว
ด้วย **merge commit หรือ fast-forward เท่านั้น** — squash/rebase เขียน SHA ใหม่ `bedd328` (`ROLLBACK_FLOOR` §6.1)
จะไม่เป็น ancestor ของ `main` แล้ว `pos-deploy` ปฏิเสธทุก SHA · **บังคับจริงแล้ว 2026-10-06:** repository ruleset
`24564072` "main: merge commit only" (target `refs/heads/main`, active, ไม่มี bypass actor) ปฏิเสธ squash/rebase บน PR เข้า `main`
(PR เข้า `develop` ยัง squash ได้ · ไม่มี bypass จึง push ตรงเข้า `main` ไม่ได้แม้เป็น admin) และ `develop` มี branch protection
เหมือน `main` (PR 0 approvals, required checks `flutter-ci-status` + `server-ci-status`, ห้าม force-push/ลบ, admin ไม่ถูกบังคับ)
· ตรวจ: `gh api repos/NuimanLP/srisurart-pos-flutter/rules/branches/main` (#628 = merge commit `65861ea`)

---

## 5. Environment, secret และเครื่อง

**`demo` = VM คณะ** (`mob04`, `172.30.58.20`, 4 vCPU · 6 GB · 48 GB) — ~~รับ inbound จากนอกมหาวิทยาลัยได้ (2026-09-04)~~
**แก้ 2026-09-15:** address อยู่ในเครือข่ายมหาวิทยาลัย ต่อจากนอกไม่ได้ ไม่มี public address/port · ขาออกผ่าน NAT ได้ →
Actions ต่อ VM ด้วย self-hosted runner บน VM (ADR-0013 addendum, §6.2)
ใช้สาธิต/ส่งงานเท่านั้น ไม่ใช่ที่ของร้าน · ~~**production host ยังไม่เลือก** เมื่อเลือกจะเป็น inventory
ที่สอง + GitHub Environment ใหม่ที่เปิด *required reviewer*~~ — **แก้:** #242 (2026-09-15) เคาะแล้วว่า
`mob04`/`demo` **คือ** production ตัวเดียว ไม่มี host ที่สองรอ · required reviewer จึงเปิดอยู่บน
`demo` ตัวนี้เลย ไม่ใช่ environment ใหม่ (#366, 2026-09-21 — ADR-0013 addendum)

GitHub Environment `demo` ถือ secret ทั้งหมด (ไม่มีอะไรอยู่ใน repo):

| secret | ใช้ทำอะไร |
|---|---|
| `DEMO_SSH_HOST`, `DEMO_SSH_USER`, `DEMO_SSH_KEY` | Ansible เข้าเครื่อง (user แรกต้องมี sudo — เจ้าของโปรเจกต์ใส่เอง) · **addendum 2026-09-15: `deploy.yml` (workflow) ไม่ใช้ตัวไหนเลย** — runner อยู่บน VM แล้ว จึงไม่ต้องเก็บ key ของ VM ใน GitHub; ใช้แค่ตอนรัน playbook ด้วยมือจากเครื่องคน |
| `DEMO_ENV_FILE` | เนื้อหา `server/.env` ทั้งไฟล์ (Postgres/Redis password, JWT keys, `CORS_ORIGINS`, Grafana admin, `ETCD_ROOT_PASSWORD`) — Ansible template ลง VM ด้วย mode 0600. 🔴 **#64 merge แล้ว (PR #113) — ก่อน deploy ครั้งถัดไปต้องเพิ่ม `ETCD_ROOT_PASSWORD` และ `GRAFANA_ADMIN_PASSWORD` เข้าไปในค่านี้ แล้วรัน `provision.yml` ใหม่** — ไม่มี `ETCD_ROOT_PASSWORD` = ทุกคำสั่ง `docker compose` บน VM (รวม `deploy.yml` เอง) fail ตั้งแต่ interpolation · ไม่มี `GRAFANA_ADMIN_PASSWORD` = monitoring ขึ้นไม่ได้ (WARNING, §6 ข้อ 9) · **addendum 2026-09-21 (#367): `CORS_ORIGINS` และ `PLATFORM_ADMIN_IPS` เพิ่งส่งเข้า container ได้จริงตั้งแต่ #367** (ก่อนหน้านั้นไม่มี compose ไฟล์ไหนส่งสองคีย์นี้ ใส่ไว้ก็ไม่มีผล) · สองตัวนี้ optional — ว่างไว้สแตกขึ้นได้ (CORS คงเป็น `'*'`) แต่ **จะปิด CORS บน VM ได้ก็ต่อเมื่อเพิ่มสองคีย์นี้ในค่านี้ แล้วรัน `provision.yml` ใหม่** · ค่าที่ตั้งแล้วไม่มี entry เลย (เช่น `,`) ทำให้ API boot fail ดัง ๆ แทนการเปิด CORS เงียบ · **addendum 2026-09-27 (#443 PR4):** `server/docker-compose.yml` เปลี่ยน default ของ `PLATFORM_ADMIN_IPS` จากว่างเป็น `172.30.0.20` (IP ของ container `platform-ui` ใหม่) แล้ว — ถ้า `DEMO_ENV_FILE` **ไม่มี**คีย์นี้เลยไม่ต้องทำอะไรเพิ่ม (`.env` ไม่มีคีย์ = compose ใช้ default `172.30.0.20` เอง) แต่ถ้า `DEMO_ENV_FILE` เคยตั้ง `PLATFORM_ADMIN_IPS=` เป็นค่าอื่นไว้อยู่แล้ว (เช่น IP แอดมินภายนอก) ต้องเติม `172.30.0.20` เข้าไปในลิสต์นั้นด้วย ไม่งั้น `platform-ui` จะผ่าน nginx `allow` แต่ไปตายที่ guard (`PLATFORM_IP_FORBIDDEN`) เงียบ ๆ — ดูแถว "ดู platform-ui" ใน §7 · **addendum 2026-09-28 (#443):** คีย์ optional ใหม่ `PLATFORM_ADMINS=user:password,user:password` (placeholder เช่น `admin:<อย่างน้อย 12 ตัวอักษร>` — ห้าม commit ค่าจริง) — api ทุกตัว upsert platform admin ตอน boot: ไม่มี → สร้าง · รหัสไม่ตรง → hash ใหม่ · ชื่อที่ลบออกจากลิสต์ **ไม่ถูกลบ/ไม่ถูกปิด** ใน DB · แยก entry ด้วย `,` แยก user/รหัสที่ `:` ตัวแรก (รหัสมี `:` ได้ มี `,` ไม่ได้) · entry ผิดรูป/user ว่าง/user ซ้ำ/รหัสสั้นกว่า 12 = api boot fail ดัง ๆ · ว่างไว้ = ไม่ทำอะไร · ต้องเพิ่มในค่านี้แล้วรัน `provision.yml` ใหม่เหมือนคีย์อื่น · **fix round 2026-09-28:** เปลี่ยนรหัสผ่านทาง env = ตั้ง `platform_admins.password_changed_at = now()` → platform token เก่าของคนนั้นใช้ไม่ได้ทันที (migration `1788652804600`) · admin ที่ถูกปิด (`is_active = false`) ไม่ถูกแตะ รายงานเป็น `inactive` ใน log · 🔴 **deploy รอบนี้เอง (migration `1788652804600`) บังคับ logout platform admin ที่มีอยู่ก่อนแล้วทุกคนครั้งเดียว** — `UPDATE platform_admins SET password_changed_at = now()` ทั้งตาราง ไม่ใช่แค่คนที่รหัสเปลี่ยนรอบนี้ ดังนั้น token เก่าทุกใบ (ที่ไม่มี `iat`) ใช้ไม่ได้ทันทีที่ migration รันเสร็จ ทุกคนต้อง login ใหม่รอบเดียวหลัง deploy นี้ · cache key ของ `PlatformAuthGuard` เปลี่ยนชื่อจาก `pa:<id>:exists` เป็น `pa:<id>:cutoff` พร้อมกัน (ฟังก์ชันเดียว `platformAdminCacheKey()`) กัน replica เก่าฝากค่า `'1'` ไว้ใน key เดิมแล้วโดนตีความเป็น "ไม่มี cutoff" ช่วง ≤ 60 วิหลัง deploy · **หน้าต่าง ≤ 60 วิ (Redis TTL) ที่ owner ยอมรับ (2026-09-28) ยังเหลืออยู่สองทาง ไม่ได้ปิดสนิท**: `bootstrap-admin --force` ไม่ลบ cache เลย และ rolling deploy ที่ replica ยังไม่ restart อาจตอบด้วยค่าที่แคชไว้ก่อน sync จนกว่า TTL หมดหรือ replica นั้นเอง sync เสร็จ — รายละเอียดเต็มอยู่ที่ ADR-0009 addendum 2026-09-28 (fix round) · 🔴 **ถ้าตั้ง `PLATFORM_ADMINS` ไว้ api ต้องต่อ Postgres ได้ตอน boot** (**owner-approved 2026-09-28**) — Postgres ล่ม/ยังไม่พร้อม = api `exit 1` แล้ว `restart: unless-stopped` วนสตาร์ตใหม่ (crash-loop) จนกว่า Postgres กลับมา ไม่ใช่ขึ้นมาแบบ degraded · log ตอน fail มีแค่ message/code ไม่มีรหัสผ่านหรือ hash · **addendum 2026-10-04 (PR #596):** คีย์ optional ใหม่ `HEALTHCHECKS_PING_URL=https://hc-ping.com/<uuid>` (ห้าม commit ค่าจริง — ใครมี URL ก็ ping แทนได้) — อ่านโดย `healthcheck-ping.sh` จาก cron บน VM เท่านั้น ไม่มี container ไหนใช้ · ว่างไว้ = `::warning::` + exit 0 ไม่ส่ง heartbeat · ต้องเพิ่มในค่านี้แล้วรัน `provision.yml` ใหม่เหมือนคีย์อื่น (หรือติดตั้งด้วยมือ, §7b) · **addendum 2026-10-13 (§10.5):** `HEALTHCHECKS_PING_URL` **ปลดแล้ว** (ลบออกได้) · คีย์ optional ใหม่ `ALERT_DISCORD_WEBHOOK=https://discord.com/api/webhooks/<id>/<token>` (**ความลับ** — ห้าม commit/วางใน chat) ส่งให้ Grafana + Gatus · ว่าง = placeholder ส่งไม่ถึงใคร + `provision.yml` เตือน · `GATUS_POS_URL` optional (ไม่ตั้ง = `https://172.30.58.20`) · **addendum 2026-12-26:** `AI_GEMINI_API_KEY` (secret, optional) = ใช้ Google Gemini แทน Ollama รูปสินค้าออกไปที่ Google (02 §3.2.1) · ส่งเข้าเฉพาะ api-1/2/3 · 🔴 `provision.yml` เขียน `.env` ทับทั้งไฟล์ — เครื่องที่ใช้ `DEMO_ENV_FILE` ต้องมีคีย์นี้ใน `DEMO_ENV_FILE` ด้วย ไม่งั้น AI ปิดเงียบหลัง provision ครั้งถัดไป · AI หยุดทำงาน: ค้น log ของ api ด้วย `AI suggestion failed` (ช่อง `reason` บอกสาเหตุ เช่น `Gemini HTTP 403 … check AI_GEMINI_API_KEY`) · **addendum 2026-12-25:** คีย์ optional ใหม่ `AI_OLLAMA_URL`, `AI_OLLAMA_MODEL` (ทดสอบกับ `gemma4:12b`), `AI_TIMEOUT_MS` (1000–25000, ว่าง = 25000) สำหรับ AI ช่วยกรอกสินค้า (02 §3.2.1) — **ไม่มีคีย์/ว่าง = ปิด ไม่ต้องทำอะไร** · ค่าผิด = ปิด + log `AI suggestion is OFF: bad configuration` ตอน boot ไม่ทำให้ api ล้ม · `AI_OLLAMA_URL` เป็น host:port เท่านั้น มี path = ปิด · api เรียกแค่ `POST /api/chat` (gateway หน้า Ollama เปิดแค่ path นี้ก็พอ; ต้องยอมให้ `messages: []` ผ่าน = คำสั่งโหลดโมเดล รอได้ถึง 60 วินาที และต้องตัดสายฝั่ง Ollama เมื่อ api ตัดสาย) · container api ต้องต่อเครื่อง AI ได้ และ rollback ไปรุ่นเก่าไม่ต้องลบคีย์ (รุ่นเก่าไม่อ่าน) |

**งบ RAM บน VM** (mem_limit ปัจจุบันรวม 3,424 MB — รวม etcd 256m แล้ว, #64, + platform-ui 32m, #443 PR4): เพิ่ม Prometheus 512m
(`--storage.tsdb.retention.time=7d --storage.tsdb.retention.size=2GB`) · Grafana 256m ·
node-exporter 64m · Gatus 64m (§10.5, 2026-10-13) → **≈ 4.3 GB จาก 6 GB** — ทุกตัวต้องมี `mem_limit` ห้ามปล่อยว่าง
🔴 **พิจารณาแล้วไม่ใช้ Wazuh / ELK:** Wazuh Server/Indexer (OpenSearch) ต้องการ RAM ขั้นต่ำ 4–5 GB ซึ่งหากนำมารันบน VM 6 GB จะเกิด Out-Of-Memory (OOM) ชนกับ POS stack (~3.4 GB) ทันที ดังนั้นสถาปัตยกรรมจึงเลือกชุดประหยัดทรัพยากรคือ **Node Exporter + Prometheus + Grafana** (~832 MB) ที่พอดีกับงบและทำงานได้อย่างปลอดภัย

**TLS (แก้ 2026-10-03, owner-approved):** ยังไม่มี DNS name (Let's Encrypt ไม่ออก cert ให้ IP) จึงใช้
**CA ส่วนตัว** จาก one-shot `certgen` (`server/docker/certgen/certgen.sh`) แทนใบ self-signed `CN=localhost` เดิม —
แอป Android (API build) ต่อ `https://172.30.58.20` ได้ก็ต่อเมื่อ trust ผู้ออกใบ **และ** SAN มี IP นั้น
* **CA** อยู่ใน volume `certs-ca` (mount เฉพาะ `certgen`) — สร้างครั้งแรกครั้งเดียว อายุ 10 ปี **ไม่สร้างใหม่เอง**
  เพราะทุก APK ฝัง public cert ของมันไว้ · `ca.key` ไม่ออกจาก VM: ไม่อยู่ใน git, ไม่อยู่ใน CI, nginx/platform-ui ก็อ่านไม่ได้
* **server cert** ใน volume `certs` (`server.crt`/`server.key` ที่ nginx เสิร์ฟ + สำเนา `ca.crt` ให้ platform-ui trust)
  SAN = `DNS:localhost, IP:127.0.0.1` + IP ของ host จาก `CERT_SAN_IPS` (ไม่ตั้ง/ว่าง = ไม่มี IP อื่น ตั้งแต่ 2027-01-01; เดิมเติม `IP:172.30.58.20` ของ `mob04`) อายุ 825 วัน · `certgen` ออกใบใหม่เองทุกครั้งที่รัน (= ทุก deploy)
  ถ้าใบไม่มี / CA นี้ไม่ได้เซ็น / SAN ไม่ตรงลิสต์ / เหลือ < 30 วัน — volume `certs` เดิมบน `mob04` (ใบ `CN=localhost`)
  จึงได้ใบใหม่ใน deploy แรกหลัง merge โดยไม่ต้องแตะ volume อื่น และ nginx/platform-ui ถูก force-recreate ในรอบเดียวกันอยู่แล้ว
* **host ที่ IP ต่างจาก `mob04` (เช่น Raspberry Pi 5):** ใส่ `CERT_SAN_IPS=<ip>[,<ip>…]` (IPv4 คั่นด้วย `,` ตัดช่องว่าง/ตัดซ้ำให้
  ลำดับตามที่ใส่) ใน `.env` ของ host นั้น (`DEMO_ENV_FILE`) — `deploy.yml` รัน `docker compose run --rm --no-deps certgen`
  ใน `/opt/pos` จึงอ่านจาก `/opt/pos/.env` ที่เดียว · ค่าที่ไม่ใช่ IPv4 → certgen exit 1 ก่อนแตะใบ/คีย์ใด ๆ ·
  เปลี่ยนลิสต์ = ออกใบ server ใหม่ด้วย **CA เดิม** (APK ที่ฝัง `pos-ca.crt` ยังใช้ได้ ถ้า SAN มี IP ที่แอปเรียก) ·
  host นั้นต้องตั้ง `CORS_ORIGINS` เป็น origin ของตัวเองด้วย และต้อง build APK ใหม่ด้วย `API_BASE_URL` ของ IP นั้น
  (`android-apk.yml` ฮาร์ดโค้ด `https://172.30.58.20` อยู่ — ยังไม่ได้แก้ แค่บันทึกไว้) · ช่วงซ้อม ใส่ **ทั้งสอง IP** ในใบเดียว
* **แอป** (`frontend/lib/core/network/pos_trust_io.dart`): build native ทั้งหมดเชื่อ system roots **บวก** CA ใน asset
  `frontend/assets/certs/pos-ca.crt` ผ่าน `SecurityContext` — ไม่มี `badCertificateCallback` ไม่ปิด verify, hostname/IP ยังถูกเช็ค
  (`frontend/test/pos_trust_test.dart`: IP ผิด = `IP address mismatch`) · asset commit ไว้**ว่าง** = trust แค่ system roots ·
  web build ใช้ trust ของเบราว์เซอร์ตามเดิม (เบราว์เซอร์ยังเตือนใบจนกว่าจะติดตั้ง `ca.crt` ในเครื่องนั้นเอง)
* 🔴 **ห้าม `down -v` / ลบ `certs-ca`** — CA หาย = `certgen` สร้าง CA ใหม่ → ทุก APK ที่ออกไปแล้วต่อ VM ไม่ได้จนกว่าจะ
  commit `ca.crt` ใหม่แล้ว build APK ใหม่ (ทำตาม runbook ข้างล่างอีกรอบ)
* **สำเนา `certs-ca` นอก VM (2026-10-23, เจ้าของสั่ง):** `ops\secrets\mob04-certs-ca-<ts>.tar.gz` (+ `.sha256`) บน PC ของเจ้าของ
  (ซิงก์ขึ้น BeeStation) — มี `ca.key` จึงเป็นความลับระดับเดียวกับ `.env` · fingerprint ของ `ca.crt` ในไฟล์ตรงกับ
  `frontend/assets/certs/pos-ca.crt` (`87:7B:B8:F7:…:54:CF:83:65`) · CA อายุ 10 ปีและไม่เปลี่ยนเอง จึงทำครั้งเดียว ไม่ใส่ใน backup รายวัน ·
  ทำซ้ำเฉพาะเมื่อ CA เปลี่ยน: `ssh mob04 'sudo docker run --rm -v srisurart-pos_certs-ca:/ca:ro --entrypoint tar <image alpine/openssl ของ certgen> czf - -C /ca .' > mob04-certs-ca-<ts>.tar.gz` ·
  **กู้บน host ใหม่ (ก่อน deploy แรก):** `docker volume create srisurart-pos_certs-ca` แล้ว
  `docker run --rm -i -v srisurart-pos_certs-ca:/ca --entrypoint tar <image เดิม> xzf - -C /ca < mob04-certs-ca-<ts>.tar.gz` — `certgen` จะเห็น CA เดิมและออกแค่ leaf ใหม่ APK เดิมใช้ต่อได้
* **rollback ไป SHA ก่อนหน้า fix นี้ปลอดภัย** (compose/platform-ui `nginx.conf` เก่า): `certgen` เก่าเห็นว่ามี `server.crt` แล้วไม่ทำอะไร ·
  `server.crt` เขียนเป็น full chain (leaf + CA) platform-ui เก่าที่ trust `server.crt` ตรง ๆ จึงยัง verify ผ่าน CA ในไฟล์นั้น
  (`certgen.test.sh`: `openssl verify -CAfile server.crt server.crt`) · nginx/แอปใช้ได้ตามเดิม

**Runbook ครั้งเดียว (owner) — ให้ APK ต่อ `mob04` ได้:**
1. merge PR นี้ → approve *Deploy (demo)* → ยืนยัน `cat /opt/pos/.current_sha` = SHA ที่ merge (run เขียวอย่างเดียวไม่นับ)
2. บน VM ตรวจใบที่ nginx เสิร์ฟจริง:
   `cd /opt/pos && IMAGE_TAG=$(cat .current_sha) docker compose -f docker-compose.yml -f vm.override.yml logs certgen`
   (ต้องเห็น `issued a new server certificate`) แล้ว
   `IMAGE_TAG=$(cat .current_sha) docker compose -f docker-compose.yml -f vm.override.yml exec -T nginx cat /etc/nginx/certs/ca.crt > /tmp/pos-ca.crt`
   `openssl s_client -connect 127.0.0.1:443 -servername localhost -CAfile /tmp/pos-ca.crt </dev/null 2>/dev/null | grep 'Verify return code'`
   → `Verify return code: 0 (ok)` · `openssl x509 -in /tmp/pos-ca.crt -noout -subject -fingerprint -sha256` → จด fingerprint
3. ก๊อปออกจาก VM ทาง SSH (ช่องทางที่ยืนยันตัวตนแล้ว — **ไม่ใช่** ดึงจาก `s_client` ผ่านเครือข่าย):
   `scp deploy@172.30.58.20:/tmp/pos-ca.crt frontend/assets/certs/pos-ca.crt` แล้ว fingerprint ต้องตรงข้อ 2
4. ตรวจจากเครื่องตัวเอง (อยู่ในเครือข่ายคณะ):
   `openssl s_client -connect 172.30.58.20:443 -CAfile frontend/assets/certs/pos-ca.crt -verify_ip 172.30.58.20 </dev/null 2>/dev/null | grep 'Verify return code'`
   → `0 (ok)` (เช็คทั้ง chain และ IP SAN แบบเดียวกับแอป)
5. commit `frontend/assets/certs/pos-ca.crt` (public cert ไม่ใช่ความลับ — `ca.key` ห้ามออกจาก VM) ผ่าน PR → merge
6. Actions → *Android APK* → Run workflow บน `main` → ลง APK `srisurart-pos-api-*` → login ได้ = จบ · ลบ `/tmp/pos-ca.crt` บน VM

**สิ่งที่ห้ามเปิดออกอินเทอร์เน็ต** (ufw เปิดแค่ 22/80/443): Postgres, Redis ×2, etcd, Bull-Board (3100),
Prometheus (9090), Grafana (3000), Gatus (3300), node-exporter — ทั้งหมดผูก loopback หรืออยู่บน compose network
เท่านั้น เข้าผ่าน `ssh -L` · `docker-compose.dev.yml` **ห้ามใช้บน VM**

---

## 6. การ deploy (Ansible) — ทำอะไรทีละขั้น

**`host-setup.sh` (ก่อน `provision.yml`, 2026-10-13):** `sudo deploy/scripts/host-setup.sh` รันบนเครื่องเป้าหมายครั้งเดียว
ก่อน playbook · ไม่เรียก Ansible · พิมพ์ผลตรวจเป็น `key=value` (OS, arch จาก `dpkg --print-architecture`, ระดับ x86-64 v1/v2+,
page size, รุ่นบอร์ด, RAM, boot disk) · รับเฉพาะ Ubuntu (26.04 LTS แนะนำ, 24.04 LTS สำรอง) — Debian ได้แต่เตือนว่ายังไม่ทดสอบ,
OS อื่น / arch ที่ไม่ใช่ amd64/arm64 / page size ≠ 4096 (Raspberry Pi OS บน Pi 5 ใช้ 16K; stack ทดสอบบน kernel 4K เท่านั้น) = ปฏิเสธ ·
RAM < 7168 MiB = เตือน · **profile `vm` (`mob04`) = รายงานอย่างเดียว ไม่เขียนอะไร** (ยกเว้น `--tailscale`) ·
**profile `pi5`:** `--data-disk boot` (คงไว้บน microSD — เตือนเรื่องการสึกของ SD) หรือดิสก์ USB/NVMe / partition ที่มี **ext4 อยู่แล้ว**
(ไม่ส่ง flag + มี TTY = เมนูเลือก, ไม่มี TTY = exit 2) → mount ที่ `/srv/pos-data` ด้วย UUID (`nofail`, `/etc/fstab` สำรองไว้ที่
`/etc/fstab.pos-bak` ครั้งเดียว; บรรทัดใหม่ผ่าน `findmnt --verify` บนไฟล์สำเนาก่อนแทนที่ — ไม่ผ่าน = `/etc/fstab` เดิมไม่ถูกแตะ) · `/etc/docker/daemon.json` = `data-root` `/srv/pos-data/docker` + `log-driver local` (log หมุน, compose ไม่มี `logging:`) + ปิด containerd-snapshotter
(image + layer ออกจาก SD ด้วย; restart Docker เฉพาะเมื่อ `daemon.json`/drop-in เปลี่ยนจริง — รันซ้ำไม่ดับ POS) · drop-in `docker.service.d/10-pos-data.conf` `RequiresMountsFor=/srv/pos-data` — ดิสก์หาย Docker
ไม่ start บนโฟลเดอร์เปล่าใน SD · 🔴 **สคริปต์ไม่ format / partition / wipe อะไรเลย** — ดิสก์ที่ไม่ใช่ ext4 ถูกปฏิเสธพร้อม**พิมพ์**คำสั่ง
(`sfdisk` + `mkfs.ext4 -L pos-data`) ระบุรุ่น/serial/ขนาดให้เจ้าของตรวจแล้วรันเอง · ปฏิเสธถ้า `daemon.json` มีเนื้อหาอื่น หรือ
`/var/lib/docker/volumes` มี volume แล้ว (ต้องรันก่อน `provision.yml`/deploy แรก) · backup ยังอยู่ `/opt/pos/backups` บน boot disk
(คนละอุปกรณ์กับ pgdata — ตั้งใจ) · `--tailscale [--lan-ip IP] [--ts-hostname NAME]` = ติดตั้งจาก apt repo ที่ลงลายเซ็นของ Tailscale +
`ip_forward` แล้ว `tailscale up --advertise-routes=<ip>/32 --advertise-tags=tag:pos-server --snat-subnet-routes=false` (login อยู่แล้ว
= `tailscale set` แก้ route แทน; แพ็กเกจติดตั้งอยู่แล้ว = ไม่แตะ apt repo/ไม่ `apt-get`; `99-tailscale.conf` ที่มีอยู่ถูกเติม ไม่ถูกเขียนทับ) — ไม่เคยรับ auth key (`docs/research/tailscale-remote-access-plan-2026-10-13.md`) ·
`--dry-run` พิมพ์ทุก action ไม่เขียนอะไร · test: `deploy/scripts/test/host-setup.test.sh` (job `nginx-check`) · ลำดับ:
`host-setup.sh` → `provision.yml` (เป็น `cloud`) → `setup-mob04-runner.sh`

`deploy/ansible/` มี 2 playbook, idempotent ทั้งคู่ (รันซ้ำได้ ไม่เปลี่ยนอะไรถ้าตรงอยู่แล้ว):

**`provision.yml`** (เครื่องเปล่า → พร้อม deploy): ติด Docker Engine + compose plugin · สร้าง user
`deploy` (docker group, key ของ CI) · ufw allow 22/80/443 · สร้าง `/opt/pos/` · วาง `server/.env`
จาก secret (0600)
· **แก้ 2026-09-23 (ตรงกับ `deploy/ansible/provision.yml` จริง):** public key ของ `deploy` มาจาก env `DEMO_SSH_KEY_PUB`
(ไม่ตั้ง = `~/.ssh/id_rsa.pub` ของเครื่องที่รัน) ไม่ใช่ "key ของ CI" — workflow ไม่ใช้ SSH เลยตั้งแต่ addendum 2026-09-15 ·
`.env` มาจาก env `DEMO_ENV_FILE` ของเครื่องคนที่รัน · playbook ยังติดตั้ง ops scripts ลง `/opt/pos/scripts/`, สร้าง
`/opt/pos/backups` (0700) และตั้ง **cron backup ทุกชั่วโมง** ของ user `deploy`: สคริปต์ดูเวลาไทยเอง (`BACKUP_SCHEDULE=1`) — 10:00 + 19:00 = เต็ม, ชั่วโมงอื่นช่วง 08:00–18:00 = เฉพาะฐานข้อมูล (`pos_backup_<ts>_hourly.sql.gz`, เก็บ 2 วัน), กลางคืน = ไม่ทำ (แก้ 2026-12-29: เดิมตั้ง `3,12` แบบ UTC แต่ Pi ใช้เวลาไทย จึงรัน 03:00 + 12:00) (`provision.yml:133–193`, §7a) ·
🔴 **เพิ่ม 2026-09-30:** `provision.yml` เป็นตัวติดตั้ง `/opt/pos/scripts` **ทางเดียว** — CD (`deploy.yml`) ไม่อัปเดต `backup-db.sh` บน VM · แก้สคริปต์ใน `main` (เช่น PR #519) แล้วต้องรัน `provision.yml` หรือ `sudo install -o deploy -g deploy -m 0755` ลงเอง แล้วเทียบ sha256 ·
🔴 **2026-10-10 (รูปสินค้า):** `backup-db.sh` เก็บ volume `product-images` เพิ่มเป็น `pos_images_<ts>.tar.gz` (+ `.sha256`, อ่านผ่าน mount `:ro` ของ container `nginx`) — กฎ `.partial`/prune/offsite เดียวกับ dump · ไม่มี volume = `::warning::` แล้ว exit 0, เก็บพลาด = `::error::` + exit 1 · **ต้อง install สคริปต์ใหม่บน `mob04` เอง** ตามบรรทัดข้างบน · 🔴 สำเนาก่อนนำเข้าแบบ replace (`/app/exports/<tenant>/pre-import/<jobId>.zip`, volume `exports`) **มีรูปสินค้าทั้งร้านอยู่ในไฟล์ด้วย** และ**ไม่มีวันถูก prune** — ทั้ง `pruneExportFiles` และ `backup-db.sh` ไม่แตะ (PDPA: ระยะเก็บเป็นการตัดสินของเจ้าของร้าน) จึงกินดิสก์ VM เพิ่มทุกครั้งที่ replace ·
🔴 **2026-10-12 (รูปหลักฐานตอนขาย):** `backup-db.sh` เก็บ volume `sale-photos` เพิ่มเป็น `pos_sale_photos_<ts>.tar.gz` (+ `.sha256`, อ่านผ่าน container `worker` — Nginx ไม่ mount volume นี้) กฎเดียวกับรูปสินค้า · **ต้อง install สคริปต์ใหม่บน `mob04` เองอีกครั้ง** (§9 "รูปหลักฐานตอนขาย") ·
**ไม่**ติดตั้ง `ansible-core`/`git`/`rclone` (§6.2 ข้อ 3, §7a)

🔴 **SSH user ของสอง playbook ต่างกันและสลับกันไม่ได้ (แก้ 2026-09-23):** `deploy.yml` รันเป็น **`deploy`** (เจ้าของ
`/opt/pos`, อยู่ใน group `docker`, **ไม่มี sudo** — playbook เป็น `become: false`) · `provision.yml` รันเป็น **`cloud`**
(มี sudo — playbook เป็น `become: true` — แต่**ไม่**อยู่ใน group `docker` และเขียน `/opt/pos` ไม่ได้) · inventory
(`deploy/ansible/inventory`) อ่าน user จาก `DEMO_SSH_USER` (ไม่ตั้ง = `deploy`) จึงต้องตั้งให้ถูกทุกครั้งที่รัน `provision.yml` ·
**ห้ามใส่ `--diff` กับ `provision.yml`** — มันพิมพ์ `/opt/pos/.env` ทั้งไฟล์ · **`--check` พิสูจน์แทบไม่ได้อะไร:**
`ansible.builtin.command` ไม่มี check mode จึงถูกข้าม แล้ว assertion ของ network pre-flight ก็ fail เพราะ `stdout` ว่าง
(false positive ที่ดูเหมือนหายนะ) และไม่เคยไปถึง task หลัง `command` ตัวแรก · `copy` ใน check mode แค่เทียบ checksum
ไม่เขียนจริง จึงซ่อนปัญหาสิทธิ์ของ user ผิดตัวด้วย — **ห้ามอ้าง run `--check` เป็นหลักฐาน**

**`deploy.yml`** (release หนึ่ง → environment หนึ่ง) รับ `image_tag=<sha>` (ว่าง = commit ล่าสุดบน `main` ที่แตะ code — เดินย้อน first-parent ด้วย `push-changes-kind.sh`; head ที่เป็น docs ล้วนไม่มี image):
1. ถ้า VM รัน SHA นี้อยู่แล้ว → จบ (ทำให้ `workflow_run` ที่ยิงซ้ำไม่ deploy สองรอบ) · `-e force_redeploy=true` ข้ามข้อนี้
   (#67 — rollback อัตโนมัติใช้ เพราะหลัง deploy fail `.current_sha` ยังชี้ release ก่อนหน้า) · อย่าลบ `.current_sha` เพื่อบังคับ
   · **เพิ่ม 2026-09-30:** `workflow_dispatch` ด้วย SHA เดิม (และ `.env` ไม่เปลี่ยน) จบตรงข้อนี้ *ก่อน* `etcd-init` และ `deploy.yml` ไม่มี input `force` — จึงทดสอบ seed `log_level` ซ้ำไม่ได้ ต้องเปลี่ยน SHA จริง (#67 comment 5912257527)
2. วาง `docker-compose.yml` (จาก `server/`) + `deploy/compose/vm.override.yml` + `nginx.conf` + config/ไฟล์หน้าเว็บของ
   `platform-ui` + init script ของ Postgres + `etcd-init.sh` — **ไม่มี `monitoring.yml`** (copy ในข้อ 9 เท่านั้น)
   — override นี้ **แทน** `image:` ทั้ง 4 จุด (`migrate`, `api-1..3`, `worker`, `bull-board`) ด้วย
   `ghcr.io/…-server:${IMAGE_TAG}` และ **ถอด `build:`** ของ `api-1` (ไม่งั้น compose จะพยายาม build
   จาก source ที่ไม่มีบน VM)
3. `docker compose pull`
3b. **backup ก่อน migration (2026-10-13, เก็บ 30 วัน เจ้าของรับรอง 2026-10-18 · release เข้า `main` `21ad935` ผ่าน PR #727 เมื่อ 2026-10-17 — deploy นั้นไม่มี migration ค้าง จึงข้าม dump ถูกต้อง · **ยังไม่เคย dump จริงบน `mob04`**):** `docker compose run --rm migrate node dist/db/migrate.js status` ด้วย image **ใหม่** (`failed_when: false`) —
   rc 0 = schema ตรงแล้ว ข้ามไป · rc ≠ 0 (มี migration ค้าง **หรือ**เช็คเองล้ม) = รัน `backup-db.sh` ของ release นี้ (ส่งขึ้น VM ด้วย `ansible.builtin.script`
   เพราะ `/opt/pos/scripts` อัปเดตเฉพาะ `provision.yml`) ด้วย `BACKUP_VOLUMES=0` (dump ฐานข้อมูลอย่างเดียว — migration ไม่แตะรูป),
   `BACKUP_KEEP_DAYS=30`, `BACKUP_RCLONE_REMOTE=""` (ไม่ upload) ลง `/opt/pos/backups-pre-migrate/` (0700, **พี่น้อง**ของ `backups/` เพื่อไม่ให้ prune รายคืนนับรวม) ·
   dump ล้ม = deploy ล้ม**ก่อน**แตะ schema และก่อน restart api/worker/nginx (ไฟล์ config ในข้อ 2 ถูก copy ไปแล้ว · `run` ของการเช็คจะ start/recreate dependency ของ `migrate` (= `postgres`) ถ้ายังไม่รันหรือ config ต่าง — แบบเดียวกับที่ `run --rm migrate` ข้อ 4 ทำมาตลอด) ·
   🔴 dump นี้คือ**ทางย้อนเดียว**ของ migration (ไม่มี down-migration) — วิธีใช้: §7 แถว "กู้ฐานข้อมูลหลัง migration เสีย"
4. `docker compose run --rm migrate` — **schema ก่อนโค้ด** ครั้งเดียว
5. `run --rm --no-deps certgen` (รอผล — ออกใบไม่สำเร็จ = deploy fail, 2026-10-03) แล้ว `up -d postgres redis-cache redis-queue htpasswd-gen etcd` (ทุกขั้นหลังจากนี้ใช้ `--no-deps` จึงต้องอยู่ในบรรทัดนี้)
   → seed key etcd ที่ยังไม่มี (§8) — ไม่ทับค่าที่มีอยู่ · ของจริง: ทำใน `etcd-init.sh` ซึ่ง playbook รันแบบ
   `docker compose run --rm etcd-init` **ก่อน** rolling restart (ข้อ 6) — enable auth → assert → txn
   `create_revision == 0` put `/pos/config/log_level` = `LOG_LEVEL` ของ `.env` (ไม่ตั้ง = `info`) · exit ≠ 0 =
   deploy fail · ตามด้วย task ที่ยิง `kv/range` แบบไม่มี credential จาก container ใหม่ ต้องได้ **400** (200 = auth ปิด)
6. rolling: `up -d --no-deps api-1` → รอ healthy → `api-2` → `api-3` → `worker`, `bull-board`
7. `docker compose run --rm web-sync` — copy `/web` จาก image web ลง volume `web` ที่ Nginx mount อ่าน
   (แบบเดียวกับ `certgen`) · Nginx ยังเป็น `nginx:1.30.9-alpine` + `server/docker/nginx/nginx.conf` เดิม ·
   🔴 **รันหลัง API ทุกตัวเป็น release ใหม่แล้ว** (ต่อจาก `worker`/`bull-board` ในข้อ 6, 2026-09-28) — web ใหม่
   คู่ API เก่าอาจเรียก endpoint/field ที่ยังไม่มี ส่วน web เก่าคู่ API ใหม่เป็นกรณีที่ server ต้องรับอยู่แล้ว
   (outbox ของ build เก่าที่ offline) · ห้ามย้ายกลับไปก่อน `migrate` · **ไม่ล้าง volume ก่อน copy**: ทุกไฟล์
   เขียนเป็นชื่อชั่วคราวแล้ว rename ทับ, ไฟล์ที่อ้างถึงไฟล์อื่นไปท้ายสุดตามลำดับ `flutter_bootstrap.js` →
   `sw.js` → `index.html`, แล้วค่อยลบไฟล์ที่ไม่อยู่ใน release — ไม่มีช่วงที่ไฟล์หาย/ครึ่งไฟล์ (ของเดิม `rm -rf` +
   `cp` วัดได้ 25 read เสียใน 10 รอบ sync, ของใหม่ 0) · **entry point มีเวอร์ชัน (2026-09-28):** CI เปลี่ยนชื่อ
   `main.dart.js` → `main.<sha12>.dart.js` และแก้ชื่อใน `flutter_bootstrap.js` + `sw.js` (`deploy/version-web-build.sh`,
   ขั้น *version the entry point* ใน `flutter.yml`) · ตอนลบ web-sync **เก็บ `main.*.dart.js` ของ release ก่อนหน้าไว้
   หนึ่ง release** (ชื่อที่ `flutter_bootstrap.js` เดิมบน volume อ้างถึง) — page load ที่ได้ bootstrap เก่าก่อนการสลับ
   จึงยังโหลด main ของตัวเองได้ ไม่ปน release · ของ release ก่อนหน้านั้นถูกลบ · ยังเหลือ: ไฟล์ที่ไม่มีเวอร์ชัน
   (`assets/`, `drift_worker.js`, `sqlite3.wasm`) ยังปนข้าม release ได้ถ้า load คร่อมการสลับพอดี (เปลี่ยนน้อย —
   `drift_worker.js`/`sqlite3.wasm` เปลี่ยนเฉพาะตอน bump drift/sqlite3) · deploy SHA เดิมซ้ำจะทำให้ main ของ release
   ก่อนหน้าหลุด (prev = ตัวเอง)
   → validate `nginx.conf` ที่เพิ่ง copy (`run --rm --no-deps nginx nginx -t` ในคอนเทนเนอร์แยก ไม่แตะตัวที่รันอยู่) →
   `up -d --no-deps --force-recreate nginx` **ทุกครั้ง** (#249 — bind mount ไฟล์เดี่ยวยึด inode เก่าหลัง
   `copy` เหมือนกรณี Prometheus/Grafana ข้อ 9 ด้านล่าง แม้แต่ `nginx -s reload` ก็ไม่ช่วยเพราะ reload
   อ่านผ่าน mount เดิม; พิสูจน์กับ Linux bind mount จริงใน `docker:27-dind` — bind mount ของ Docker Desktop
   บน Windows path ไม่โชว์บั๊กนี้เพราะ resolve ด้วย path ไม่ใช่ inode) ถ้า config พังจะ fail deploy ตั้งแต่
   ข้อ validate โดยที่ Nginx ตัวเดิมยังรันอยู่ → validate `nginx.conf` ของ `platform-ui` แบบเดียวกัน (ในคอนเทนเนอร์
   `nginx` ด้วย `-c` — ห้าม `run … platform-ui` เพราะ IP คงที่ชนตัวที่รันอยู่) → `up -d --no-deps --force-recreate platform-ui`
8. `GET /health/ready` ต้อง 200 จาก Nginx ไม่งั้น playbook fail (สีแดงใน Actions) → **smoke test (2026-12-29,
   `deploy/scripts/post-deploy-smoke.sh`, อ่านอย่างเดียว):** ไฟล์เว็บตรงกับ image, login ของ user ที่ไม่มีจริงได้ 401, api/worker/bull-board
   อยู่นิ่ง 30 วิ — ไม่ผ่าน = playbook fail และ `pos-deploy.sh` rollback เอง → บันทึก SHA ลง `.current_sha`
9. monitoring overlay (#121) **หลัง**ข้อ 8 เสมอ และ **ไม่ทำให้ deploy fail** — Grafana/Prometheus
   ช้าหรือพังแค่พิมพ์ WARNING (`block`/`rescue`) เพราะ release ของ POS ผ่าน gate และถูกบันทึกไปแล้ว
   (ตัดสินใจรอบ review PR #135: monitoring ไม่ใช่ gate ของเคาน์เตอร์) · ข้อ 2–8 ใช้แค่
   `-f docker-compose.yml -f vm.override.yml` **ไม่โหลด `monitoring.yml`** — การ copy `monitoring.yml` +
   config, prune, pull image ของ Prometheus/Grafana และ `up` อยู่ใน block ทั้งหมด ดังนั้น Docker Hub ล่ม
   หรือไม่มี `GRAFANA_ADMIN_PASSWORD` ไม่กัน release ของ POS (ตอน `up` ของ POS compose จะเตือน
   "orphan containers" ของ monitoring — ไม่มี `--remove-orphans` จึงไม่ลบ) · deploy SHA เดิมซ้ำจบที่ข้อ 1
   ดังนั้นแก้ monitoring แล้วรอ release ถัดไป หรือรัน tag เดิมด้วย `-e force_redeploy=true` (rollout POS ทั้งรอบ)

**กติกา migration ที่ตามมา (expand/contract):** เพราะ migrate รันก่อน restart และ**ไม่มี down-migration**
โค้ดเวอร์ชันเก่าต้องยังรันบน schema ใหม่ได้ระหว่าง rolling — เพิ่มคอลัมน์ได้ ลบ/rename ต้องแยกเป็น
2 release

**Rollback** = รัน `deploy.yml` ด้วย `image_tag` ของ release ก่อนหน้า (`workflow_dispatch` ของ
`deploy.yml` รับ SHA — ต้องมี runner #67 — ติดตั้งแล้ว 2026-09-30 และเส้นทาง rollback ด้วย dispatch พิสูจน์แล้ว 2026-09-30 (run `36687687309`; auto-rollback พิสูจน์แล้วเย็นวันเดียวกัน run `36720675552`); playbook ด้วยมือเป็นทางสำรอง ดู §7 แถว rollback) · schema ไม่ถอย

**ข้อจำกัดที่รู้แล้วยอมรับบน `demo`:** rolling restart ไม่มี drain — Nginx เตะ instance หลัง
`max_fails=2` ใน 10 วินาที และ**ไม่ retry POST** จึงมี 502 กับ `POST /sales` ที่ค้างอยู่บน instance
ที่กำลัง restart ได้ · ทางแก้ทีหลัง: `proxy_next_upstream non_idempotent` เมื่อ idempotency (#18)
คลุมทุก write แล้ว · **Nginx เองก็ถูก force-recreate ทุก deploy ตั้งแต่ #249** (ไม่ใช่แค่ตอน
`nginx.conf` เปลี่ยน) ด้วยเหตุผลเดียวกับ Prometheus/Grafana ข้อ 9 ด้านล่าง — connection ที่ค้างอยู่ตอน
recreate เจอ blip สั้น ๆ แบบเดียวกับย่อหน้านี้ ทุกครั้งที่ deploy ไม่ใช่แค่ตอน config เปลี่ยน; config ถูก
validate ด้วย `nginx -t` ในคอนเทนเนอร์แยกก่อนเสมอ ถ้าพังจะ fail deploy โดย Nginx ตัวที่รันอยู่ไม่โดนแตะ

### 6.1 trigger ของ `deploy.yml`

> **แก้ 2026-12-30 (เจ้าของตัดสินใจ):** เลิกใช้ `mob04` แล้ว — `deploy.yml` ชื่อ workflow เป็น **`Deploy (pi5)`** เหลือ job `resolve`,
> `pi5-images`, `deploy-pi5` และ dispatch รับแค่ `image_tag` · job `deploy` (environment `demo`, runner `mob04-demo`,
> concurrency `deploy-demo`) ถูกลบ — §6–§6.3 ที่พูดถึงสิ่งเหล่านี้คือประวัติ · Pi ยัง deploy ด้วยมือ (ยังไม่มี runner และ `PI5_CD`)

```yaml
on:
  workflow_run:
    workflows: ["Server CI", "Flutter CI"]
    types: [completed]
    branches: [main]          # แก้ 2026-09-23: มีในไฟล์จริง (.github/workflows/deploy.yml:37)
  workflow_dispatch:
    inputs: { image_tag: { description: SHA ที่จะ deploy (rollback) } }
```

> **แก้ 2026-09-23:** ชื่อ workflow จริงคือ **`Deploy (demo)`** · job คือ `resolve` (ชื่อแสดง *resolve release*) และ `deploy`
> (ชื่อแสดง *deploy to demo*) · 🔴 **run สีเขียวไม่ได้แปลว่ามีอะไรถึง VM** — เมื่อ `images_ready != 'true'` job `deploy` ถูก
> skip แต่ทั้ง run ยังเป็น *success* (`deploy.yml:140`) · และตั้งแต่ #366 ทุก run ที่ผ่าน `resolve` จะค้าง *Waiting* ที่ environment
> `demo` จนกว่า `NuimanLP` จะ approve — run ที่ค้างรออนุมัติ**ไม่ถูกแทน**ด้วย run ใหม่ (สังเกต 2026-09-23 — ดูสถานะต้นไฟล์) ·
> หลักฐานเดียวว่า deploy แล้วคือ `/opt/pos/.current_sha` บน VM

* job รันเมื่อ `conclusion == 'success' && head_branch == 'main' && event == 'push'`
* **ใช้ `github.event.workflow_run.head_sha` เสมอ** — ทั้ง checkout และค้นหา tag (`github.sha` ใน
  `workflow_run` = head ของ default branch *ตอนนั้น* ไม่ใช่ commit ที่ trigger)
* เช็คว่า GHCR มี tag `<head_sha>` **ครบทั้ง 2 image** (registry API, anonymous token ได้เพราะ public)
  ถ้ายังไม่ครบ → จบเฉย ๆ (neutral) — workflow อีกตัวที่จบทีหลังจะยิงมาอีกรอบแล้วเจอครบ
  (ทุก merge ที่มี code จึงเห็น Deploy **2 run** — run แรกมัก skip เขียวเพราะ image อีกตัวยังไม่มา · approve run ที่สอง, 2026-10-06)
* `concurrency: { group: deploy-demo, cancel-in-progress: false }` — **ห้าม** cancel กลาง rolling restart ·
  กรณีสอง run เห็นครบพร้อมกัน ข้อ 1 ของ playbook กันไว้อีกชั้น
* PR ที่แตะ `deploy/**` มี gate เล็ก: `ansible-lint` + `docker compose config` ของ override — ~~**ยังไม่ได้ทำ**~~
  **แก้ 2026-10-13:** `ansible-lint` ทำแล้ว (`ci-guards`, PR ที่แตะ `deploy/ansible/**`, §2c) · `docker compose config` ของ override
  **ยังไม่ได้ทำ** (ไม่อยู่ใน #67; ตอนนี้มีแค่ `deploy/scripts/validate.sh` ที่รันด้วยมือ)

**ของจริง (#67) — `.github/workflows/deploy.yml` + `deploy/scripts/pos-deploy.sh` ตรงกับข้างบน บวกสิ่งที่ addendum ADR-0013 เพิ่ม:**

* job `resolve` (GitHub-hosted): หา SHA (`workflow_run.head_sha` หรือ input ของ `workflow_dispatch`, ว่าง = head ของ `main`)
  → **ต้องเป็น commit บนประวัติของ `main`** → **`workflow_run` deploy เฉพาะ head ปัจจุบันของ `main`** → `verify-ghcr-tags.sh`:
  exit 0 = ครบ · exit 1 (404) ใน `workflow_run` = `::notice` จบเขียว, ใน `workflow_dispatch` = แดง · exit 2 (ถาม GHCR ไม่ได้) =
  **แดงเสมอ** — registry ล่มต้องไม่ดูเหมือน "image ยังไม่มา"
  * เหตุผลของ "head เท่านั้น": concurrency ของ GitHub เก็บ run ที่*รอ*ได้ตัวเดียวต่อ group — ถ้าไม่มีกฎนี้ การ re-run CI ของ
    commit เก่าจะเข้าไปแทน deploy ของ release ใหม่ที่รออยู่ แล้ว release ใหม่ไม่ถูก deploy จนกว่าจะ merge ครั้งถัดไป ·
    ผลที่ยอมรับ: merge สองครั้งติดกัน deploy แค่ตัวหลัง และถ้า CI ของตัวหลังแดง ไม่มีอะไร deploy จน merge ถัดไป (หรือสั่งมือ)
* job `deploy` (`runs-on: [self-hosted, srisurart-demo-deploy]`, `environment: demo`, concurrency `deploy-demo`
  `cancel-in-progress: false` ระดับ job, `timeout-minutes: 50`): **ไม่ checkout อะไร** ขั้นเดียวคือ
  `sudo -n -u deploy /usr/local/bin/pos-deploy auto|manual <sha>` (`auto` = `workflow_run`, `manual` = `workflow_dispatch`)
* `pos-deploy` (รันเป็น `deploy`, lock ด้วย `flock` รอสูงสุด 5 นาที — งบของ job 50 นาที = 2 รอบ × (20 + 1 นาที grace) + 8 นาทีสำหรับ
  lock/fetch/checkout): fetch `main` ลง `/home/deploy/pos-deploy/repo` เอง → ปฏิเสธ commit ที่
  ไม่อยู่บน `main` หรือเก่ากว่า `ROLLBACK_FLOOR` (= merge ของ #617 `bedd328` ตั้งแต่ #616 — โค้ดก่อนนั้นเขียน id แบบ text ลง schema UUID ไม่ได้, ทุก write 22P02/500 · เดิม = merge ของ #233 `4f3a244` · ใช้ได้ต่อเมื่อ `develop` เข้า `main` แบบ **merge commit** — ดู `handoff_log/runbook-616-uuid-cutover-mob04.md`) →
  `auto` และ SHA นี้เป็น ancestor ของ `.current_sha` → ไม่ deploy → checkout SHA นั้น (compose/nginx.conf/playbook ตรงกับ image
  ของ release นั้น — rollback ได้ไฟล์เก่ากลับมาด้วย) → `ansible-playbook -i 'vm-demo,' -e ansible_connection=local deploy.yml`
  **จำกัด 20 นาทีต่อรอบ** (compose ที่ค้างจึงเป็น fail ของรอบนั้นแล้วยัง rollback ได้ — ถ้าปล่อยให้ชน timeout ของ job, job ถูก
  cancel และไม่มีอะไรรันต่อ) · ข้อที่ยอมรับ: ถ้าค้างใน monitoring block (§6 ข้อ 9) ซึ่งรัน**หลัง**เขียน `.current_sha` แล้ว watchdog
  จะ kill แล้ว rollback release ที่ healthy อยู่ทิ้ง
* **rollback อัตโนมัติ:** รอบ deploy fail และ `.current_sha` มีค่าอื่น → checkout release นั้น → playbook
  `-e force_redeploy=true` (§6 ข้อ 1) · **ไม่ลบ `.current_sha`** · run ยัง**แดง** · ปฏิเสธถ้า playbook ของ release นั้นยังไม่รู้จัก
  `force_redeploy` (release ก่อน PR #237 merge) — ต้อง rollback ด้วยมือ · rollback หลัง fail ที่เกิด**ก่อน**แตะ container
  (pull ไม่ได้, network pre-flight ของ #148) = rolling restart release เดิมฟรีหนึ่งรอบ ไม่เสียหาย · pre-flight fail เหมือนกันทุก SHA
  จึง rollback fail ด้วย และ `.current_sha` ไม่ถูกแตะ
* 🔴 **rollback ไป release ก่อน alerting (2026-10-13)** — ไม่ว่าอัตโนมัติหรือมือ — ทิ้ง container `gatus` และ 10 rule ของ Grafana ไว้
  → ต้องเก็บกวาดด้วยมือ: §7 แถว "rollback ข้าม release alerting"
* 🔴 **กด Cancel ใน Actions ไม่หยุด deploy ที่เริ่มแล้ว** — ตั้งแต่ checkout release แรก `pos-deploy` ไม่รับ INT/TERM/HUP และ
  playbook รันใน session ของตัวเอง (`setsid`) จึงรันจนจบ **รวม rollback** · run ใน Actions ขึ้น cancelled ทันที แต่ผลจริงอยู่ที่
  `/home/deploy/pos-deploy/last-deploy.log` และ `/opt/pos/.current_sha` · ตั้งใจ: หยุดกลาง rolling restart = VM รันสอง version ·
  run ถัดไปที่เริ่มระหว่างนั้นรอ lock 5 นาทีแล้วแดงถ้ายังไม่เสร็จ — สั่งใหม่เมื่อ log จบ (ทดสอบแล้ว: INT+TERM ถึง sudo, process group
  ของมัน และ `pos-deploy` แล้ว KILL sudo ระหว่าง deploy และระหว่าง rollback — ทั้งสองรันจนจบ)
* 🔴 **job ที่รอ approval ถือ slot `deploy-demo` อยู่แล้ว** (ตรวจ 2026-09-30, runs `36720120003`/`36720131701`) — ตราบที่ยังไม่ approve/reject job อื่นไม่ได้ deploy ซ้อน
* **concurrency:** run ที่*รอ*อยู่ถูกแทนด้วย run ใหม่ได้ (ตัวที่*กำลังรัน*ไม่ถูกแตะ) — **rollback ด้วยมือที่รออยู่อาจถูก deploy อัตโนมัติ
  ของ merge ใหม่แซง** ดูว่า run ของตัวเองขึ้น cancelled หรือไม่ แล้วสั่งใหม่
* 🔴 **`pos-deploy.sh` และ `runner-job-started.sh` บน VM เป็นสำเนาที่เจ้าของติดตั้ง** — PR ที่แก้สองไฟล์นี้ไม่มีผลจนกว่าจะติดตั้งใหม่
  (§6.2 ข้อ 4)

### 6.2 self-hosted runner บน VM `demo` — ติดตั้งครั้งเดียว (เจ้าของโปรเจกต์)

ทำตามลำดับ **ข้อ 1 และ 4 ต้องเสร็จก่อนข้อ 5** (repo public — ADR-0013 addendum 2026-09-15 ข้อบังคับความปลอดภัย)

> **หมายเหตุ 2026-09-30:** ข้อ 1–6 ทำเสร็จบน `mob04` แล้ว (ข้อ 7: rollback พิสูจน์แล้วทั้งสองทาง — ดูแถว rollback §6.3) (fork approval = `all_external_contributors`, branch policy `main`, runner `mob04-demo` online, deploy จริงครั้งแรกสำเร็จ) — ข้อความ 2026-09-23 เดิมที่ว่า "ยังไม่มีข้อไหนทำเสร็จ / 0 runner" ล้าสมัยแล้ว · FortiGate คลี่คลาย 2026-09-29 (ดูต้นไฟล์) ·
> มีสคริปต์ `deploy/scripts/setup-mob04-runner.sh` (commit `b687411`) ที่รวมข้อ 4–5 ไว้ในคำสั่งเดียว — **ตรวจก่อนใช้:**
> สคริปต์นั้น~~**ไม่ได้**ตรวจ sha256 ของ tarball runner ตามข้อ 5~~ (แก้แล้ว #67 2026-09-29: รับ version + sha256 เป็น argument บังคับ
> และ `sha256sum -c` ก่อนแตกไฟล์) และ**ไม่ได้**ตั้งข้อ 1 (fork approval) ให้ — ข้อ 1 ยังต้องทำก่อนเสมอ
>
> **arch + ชื่อ/label (2026-10-13):** สคริปต์เลือก tarball ตาม `uname -m` — `x86_64` → `actions-runner-linux-x64-<VER>`,
> `aarch64` → `actions-runner-linux-arm64-<VER>` (เช่น Raspberry Pi 5), อย่างอื่นปฏิเสธ · sha256 ที่ส่งต้องเป็นของ arch **เครื่องนั้น**
> (หน้า New self-hosted runner เลือก Linux + x64 หรือ ARM64) · `RUNNER_NAME` (ค่าเริ่ม `mob04-demo`) และ `RUNNER_LABELS`
> (ค่าเริ่ม `srisurart-demo-deploy`) override ได้ทาง env — **บน `aarch64` บังคับต้องใส่ทั้งสองค่า** (ค่าเริ่มเป็นของ `mob04` และ `config.sh --replace` จะยึด registration `mob04-demo` ไป) · **`sudo` ล้าง env** จึงต้องส่งผ่าน sudo:
> `sudo RUNNER_NAME=pi5-deploy RUNNER_LABELS=<label> ./setup-mob04-runner.sh <token> <ver> <sha256>` · 🔴 **ห้าม runner สองตัวใช้ label
> `srisurart-demo-deploy` ร่วมกัน** — job `deploy` เลือกด้วย label นี้ GitHub จะส่ง deploy ไปเครื่องไหนก็ได้ที่ว่าง

1. **กัน fork PR ไม่ให้รันเองได้** — Settings → Actions → General → *Approval for running fork pull request workflows
   from contributors* = **Require approval for all external contributors** (✅ ตั้งแล้ว 2026-09-30; เดิม 2026-09-23 เป็น
   `first_time_contributors` — ตรวจด้วย `gh api …/actions/permissions/fork-pr-contributor-approval`) หรือ:
   ```bash
   gh api -X PUT repos/NuimanLP/srisurart-pos-flutter/actions/permissions/fork-pr-contributor-approval \
     -f approval_policy=all_external_contributors
   ```
2. **Environment `demo` + deployment branch `main` + required reviewer** — 🔴 **แก้ 2026-09-21 (#366,
   ADR-0013 addendum):** ตอนเขียนขั้นตอนนี้ครั้งแรก `demo` ยังตั้งใจให้ deploy อัตโนมัติไม่มีคนอนุมัติ ตอนนี้
   **ไม่ใช่แล้ว** — เจ้าของเลือก option 3 ของ #366: auto-trigger เดิมอยู่ แต่ `demo` ต้องมี **required
   reviewer (`NuimanLP`, user id `64192543`) เปิดอยู่เสมอ** คำสั่งด้านล่างใส่ `reviewers` ไว้ใน `PUT` เดียวกับ
   deployment branch policy แล้ว (ไม่ใช่คนละคำสั่ง) เพื่อไม่ให้การรันซ้ำครั้งไหนพลาดตัดมันทิ้ง — ยังไม่เคย
   พิสูจน์ว่า endpoint นี้คง field ที่ไม่ได้ส่งไว้เสมอ ใส่ตรง ๆ ทุกครั้งปลอดภัยกว่าเดา — **หลังรันให้ตรวจ**
   `gh api repos/NuimanLP/srisurart-pos-flutter/environments/demo --jq '.protection_rules'` ต้องเห็น
   `required_reviewers` ที่มี `NuimanLP`:
   ```bash
   gh api -X PUT repos/NuimanLP/srisurart-pos-flutter/environments/demo --input - <<'JSON'
   {
     "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true },
     "reviewers": [{ "type": "User", "id": 64192543 }]
   }
   JSON
   gh api -X POST repos/NuimanLP/srisurart-pos-flutter/environments/demo/deployment-branch-policies \
     -f name=main -f type=branch
   ```
   ✅ **2026-09-30:** `deployment_branch_policy` ตั้งเป็น `custom_branch_policies:true` + branch `main` แล้ว (ข้อความถัดไปคือสถานะเดิม 2026-09-23 เก็บเป็นประวัติ)
   ~~🔴 **สถานะจริง 2026-09-23 (`gh api` อ่านอย่างเดียว):** `required_reviewers` = `NuimanLP` ✅ แต่
   `deployment_branch_policy` = **`null`** — คำสั่ง `POST …/deployment-branch-policies` ด้านบน**ไม่ได้มีผล**อยู่ (หรือไม่เคยรัน)
   ADR-0013 addendum 2026-09-21 บันทึกค่า `null` นี้ไว้ตอนเปิด reviewer · ตอนนี้กันด้วย `if:` ใน workflow + hook + `pos-deploy`
   ที่รับเฉพาะ `main` อยู่แล้ว แต่ branch policy ที่ขั้นนี้ตั้งใจไว้ไม่มี — **เจ้าของตัดสินว่าจะรันซ้ำหรือไม่** (agent ไม่แตะ setting)~~
   workflow **ไม่ต้องใช้ secret** — ไม่ต้องใส่ `DEMO_SSH_*` ลง GitHub (addendum) · `DEMO_ENV_FILE` ยังเป็นค่าที่
   `provision.yml` ใช้ตอนรันด้วยมือ
3. **ของที่ VM ต้องมี** (ในฐานะ user ที่มี sudo เช่น `cloud`): `sudo apt-get install -y ansible-core git` ·
   `.env` ต้องครบตาม §5 และ handoff 2026-09-15 §5 (รวม `JWT_PLATFORM_SECRET`) — ไม่งั้น deploy แรกจะ fail แล้ว rollback
   ไม่มีที่ไป (ยังไม่มี `.current_sha`)
4. **user `gha-runner` + wrapper + sudoers + hook** (ในฐานะ user ที่มี sudo · ใช้ไฟล์จาก `main` ที่ merge แล้ว ไม่ใช่จาก branch ·
   **ทำซ้ำสาม `install` เมื่อ PR ที่ merge แก้ `pos-deploy.sh` หรือ `runner-job-started.sh`**):
   ```bash
   git clone --depth 1 https://github.com/NuimanLP/srisurart-pos-flutter.git /tmp/pos-src
   sudo useradd --create-home --shell /bin/bash gha-runner        # ไม่มีรหัสผ่าน, ไม่อยู่ใน group docker/deploy
   sudo install -o root -g root -m 0755 /tmp/pos-src/deploy/scripts/pos-deploy.sh /usr/local/bin/pos-deploy
   sudo install -d -o root -g root -m 0755 /usr/local/lib/pos-runner
   sudo install -o root -g root -m 0755 /tmp/pos-src/deploy/scripts/runner-job-started.sh /usr/local/lib/pos-runner/job-started.sh
   # sudoers: ตรวจไฟล์ชั่วคราวก่อน แล้วค่อยวางเข้าที่ — ไฟล์ผิดใน /etc/sudoers.d ทำให้ sudo ใช้ไม่ได้ทั้งเครื่อง (VM ไม่มีรหัส root)
   t=$(mktemp) \
     && printf '%s\n' 'Defaults!/usr/local/bin/pos-deploy env_reset' \
          'gha-runner ALL=(deploy) NOPASSWD: /usr/local/bin/pos-deploy' > "$t" \
     && sudo visudo -cf "$t" \
     && sudo install -o root -g root -m 0440 "$t" /etc/sudoers.d/pos-deploy \
     && rm -f "$t"
   sudo chmod 0750 /home/deploy                                   # gha-runner อ่าน clone ของ deploy ไม่ได้
   rm -rf /tmp/pos-src
   id gha-runner                                                  # ต้องไม่มี docker ในรายการ group
   ```
5. **ติดตั้ง runner เป็น `gha-runner`** และตั้ง hook:
   ```bash
   # เครื่องเจ้าของ: token ลงทะเบียน (อายุ 1 ชั่วโมง, ใช้ครั้งเดียว) — อย่าวางลง chat/issue/commit
   gh api -X POST repos/NuimanLP/srisurart-pos-flutter/actions/runners/registration-token --jq .token

   # บน VM
   sudo -iu gha-runner
   mkdir -p ~/actions-runner && cd ~/actions-runner
   # ดาวน์โหลด + ตรวจ sha256 ตามเวอร์ชันที่หน้า Settings → Actions → Runners → New self-hosted runner (Linux x64) แสดง
   curl -fsSLo runner.tar.gz https://github.com/actions/runner/releases/download/v<VER>/actions-runner-linux-x64-<VER>.tar.gz
   echo "<SHA256 จากหน้านั้น>  runner.tar.gz" | sha256sum -c
   tar xzf runner.tar.gz && rm runner.tar.gz
   ./config.sh --unattended --url https://github.com/NuimanLP/srisurart-pos-flutter \
     --token <TOKEN> --name mob04-demo --labels srisurart-demo-deploy --work _work
   echo 'ACTIONS_RUNNER_HOOK_JOB_STARTED=/usr/local/lib/pos-runner/job-started.sh' >> .env
   sudo -n -u deploy /usr/local/bin/pos-deploy 2>&1 | grep -q usage && echo "sudoers ok"   # ต้องพิมพ์ sudoers ok
   exit

   # กลับเป็น user ที่มี sudo: ติดตั้งเป็น systemd service ที่รันในนาม gha-runner
   cd /home/gha-runner/actions-runner
   sudo ./svc.sh install gha-runner && sudo ./svc.sh start && sudo ./svc.sh status
   ```
   ลงทะเบียนกับ **repo** (URL ข้างบน) ไม่ใช่ระดับ account · ไม่เปิด port ใดเพิ่ม — runner ต่อขาออก 443 ไป `github.com`,
   `api.github.com`, `*.actions.githubusercontent.com` และ `pos-deploy` fetch จาก `github.com` (ufw `default allow outgoing`
   อยู่แล้ว) · ห้ามใส่ label นี้ให้ runner อื่น
6. **ตรวจ:** `gh api repos/NuimanLP/srisurart-pos-flutter/actions/runners --jq '.runners[] | {name,status,labels:[.labels[].name]}'`
   ต้องเห็น `online` + `srisurart-demo-deploy` → Actions → *Deploy (demo)* → Run workflow (ว่าง = head ของ `main`) · ใน log ของ
   job `deploy` ต้องยืนยันสามข้อ:
   * ขั้น hook พิมพ์ `runner-job-started: repository=NuimanLP/srisurart-pos-flutter workflow_ref=…/deploy.yml@refs/heads/main
     event=workflow_dispatch` — ถ้ามี `<unset>` แปลว่า runner ไม่ส่งตัวแปรนั้นให้ hook: hook จะปฏิเสธ**ทุก** deploy (fail-closed)
     ต้องแก้ hook ก่อนใช้งาน ห้ามปิด hook เฉย ๆ
   * run แรกของ `workflow_run` ที่จบด้วย notice "GHCR does not have both images yet" ต้องแสดง job `deploy` เป็น **skipped** และ
     **ไม่**ไปยึดช่อง `deploy-demo` (run ที่สองของ merge เดียวกันต้องเริ่มได้ทันที ไม่ขึ้น "waiting for a pending job")
   * `pos-deploy: running=… release=… mode=…` แล้ว playbook recap `failed=0`
7. **พิสูจน์ AC ของ #67** ด้วย run จริง: merge หนึ่งครั้ง = run แรกจบ notice "not deploying", run ที่สอง deploy · run ซ้ำ SHA
   เดิม = playbook จบที่ข้อ 1 · manual run SHA เก่า = rollback · แนบลิงก์ run ใน #67

ถอด runner: `sudo ./svc.sh stop && sudo ./svc.sh uninstall` แล้ว `./config.sh remove --token <token จาก .../runners/remove-token>`
ในนาม `gha-runner` · ลบ `/etc/sudoers.d/pos-deploy`

---

## 7. Runbook

| งาน | ทำอย่างไร |
|---|---|
| ครั้งแรก | รัน `provision.yml` ด้วยมือครั้งเดียว (ค่าจาก `DEMO_ENV_FILE`, §5) → §6.2 ข้อ 1–6 (fork approval, Environment `demo` **ไม่มี secret**, `ansible-core`, `gha-runner` + wrapper + hook, runner) → merge อะไรก็ได้ขึ้น main → image ทั้งสองอยู่บน GHCR และ **public อยู่แล้ว** (ไม่ต้องสลับด้วยมือ — ตรวจแล้ว 2026-09-10) → ~~deploy อัตโนมัติ~~ **แก้ 2026-09-23:** job `deploy` ค้าง *Waiting* จน `NuimanLP` approve (#366) แล้วจึง deploy · ~~🔴 บน `mob04` runner ยังไม่ติดตั้ง~~ (ติดตั้งแล้ว 2026-09-30) · ~~`pull` จาก `ghcr.io` ถูก FortiGate ตัด~~ คลี่คลาย 2026-09-29 (แถวถัดไป) · `provision.yml` รันเป็น `cloud`, `deploy.yml` รันเป็น `deploy` (§6) |
| **SSH host key — ตรึงก่อนรัน Ansible ผ่าน SSH (เพิ่ม 2026-10-13 · PR #723 — release แล้วใน `main` `21ad935` 2026-10-17)** | `deploy/ansible/ansible.cfg` **ไม่ปิด** host key checking แล้ว (เอา `host_key_checking = False` ออก) → host ที่ยังไม่อยู่ใน `~/.ssh/known_hosts` ของเครื่องที่รัน = `Host key verification failed` ไม่ใช่ "เชื่อไปก่อน" · ทำครั้งเดียวต่อเครื่อง/ต่อ host: (1) **owner อ่าน fingerprint จาก console ของ VM เอง** (หน้าจอ console ของ hypervisor / จอที่ต่อกับ Pi — **ไม่ใช่ผ่าน SSH** เพราะ SSH คือสิ่งที่กำลังจะพิสูจน์): `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` แล้วประกาศค่า `SHA256:…` ให้ทีม · (2) บนเครื่องที่จะรัน: `ssh-keyscan -t ed25519 172.30.58.20 > /tmp/vm.keyscan && ssh-keygen -lf /tmp/vm.keyscan` → `SHA256:…` ต้อง**ตรงทุกตัว**กับข้อ 1 · ตรง → `cat /tmp/vm.keyscan >> ~/.ssh/known_hosts` · ไม่ตรง → **หยุด** ห้ามเพิ่ม (คนกลาง หรือ VM ถูกสร้างใหม่ — ถาม owner) · มี entry อยู่แล้ว (`ssh-keygen -F 172.30.58.20`) ก็เทียบ fingerprint แบบเดียวกัน · VM เปลี่ยน key จริง (owner ยืนยัน): `ssh-keygen -R 172.30.58.20` แล้วทำใหม่ · Windows (`ans` ใน container): ฟังก์ชันคัด `known_hosts` จาก `$SSHDIR` เข้า container — ทำขั้น (2) ใน Git Bash ก่อน · **CD ไม่กระทบ:** `pos-deploy.sh` รัน `deploy.yml` ด้วย `ansible_connection=local` บน VM เอง ไม่ผ่าน SSH |
| **`docker compose pull` บน VM fail ด้วย `x509: certificate is not valid for any names` (เพิ่ม 2026-09-23 · คลี่คลาย 2026-09-29)** | **2026-09-29:** `docker pull` SHA เต็มจาก `mob04` สำเร็จ และ TLS ไป `ghcr.io`, `registry-1.docker.io`, `gcr.io`, `github.com`, `api.github.com`, `*.actions.githubusercontent.com` verify ผ่าน (ใบ FortiGate มี SAN `*.ghcr.io`/`ghcr.io` แล้ว) — แถวนี้เก็บไว้เผื่อ inspection กลับมา · ไม่ใช่บั๊กใน repo — FortiGate ของคณะทำ SSL inspection กับ `ghcr.io` จาก `172.30.58.20` ด้วยใบที่ไม่มี SAN · trust CA ของ Fortinet **ไม่ช่วย** · ทางแก้จริง: ฝ่ายเครือข่ายยกเว้น `ghcr.io`, `registry-1.docker.io`, `gcr.io` ให้ `172.30.58.20` (งานเจ้าของ/ฝ่ายเครือข่าย ไม่ใช่ PR) · `docker save`/`load` ด้วยมือ = ทางกู้วันเดโมเท่านั้น **ห้ามบันทึกว่าเป็น CD** และไม่เขียน `.current_sha` ผ่าน pipeline · หลักฐาน: `docs/handoff_log/handoff_demo-335-merge-and-cd-blocked_21_09_2026.md` §4.7 |
| ดู Grafana / Prometheus / Bull-Board / Gatus | `ssh -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 -L 3100:127.0.0.1:3100 -L 3300:127.0.0.1:3300 deploy@<vm>` (Gatus = `http://127.0.0.1:3300`, §10.5) |
| ดู platform-ui (#443 PR4, แผงควบคุมแพลตฟอร์มแบบเว็บ) | `ssh -L 3200:127.0.0.1:3200 deploy@<vm>` แล้วเปิดเบราว์เซอร์ที่ `http://127.0.0.1:3200` (เหมือน Grafana ข้างบน — SSH tunnel เข้ารหัสอยู่แล้ว, publish แค่ host loopback) · login ด้วย platform admin ที่มีอยู่ (สร้างผู้ดูแลใหม่ทำผ่าน CLI บนเซิร์ฟเวอร์ หรือคีย์ `PLATFORM_ADMINS` ใน `.env` ตอน api boot (#443, ดู §5 `DEMO_ENV_FILE`) — หน้าเว็บนี้ไม่มีปุ่มนั้น) · token เก็บใน `sessionStorage` ของเบราว์เซอร์ อายุ 1 ชม. ไม่มี refresh — หมดอายุแล้ว login ใหม่ · 🔴 **สามอย่างต้องเปลี่ยนพร้อมกันเสมอ** ถ้าจะย้าย/เปลี่ยน IP ของ `platform-ui`: (1) `ipv4_address: 172.30.0.20` ของ service `platform-ui` ใน `server/docker-compose.yml`, (2) `allow 172.30.0.20;` ใน `location /api/v1/platform/` ของ `server/docker/nginx/nginx.conf`, (3) `PLATFORM_ADMIN_IPS` (ต้องมี IP เดียวกันอยู่ในลิสต์ — ค่า default ใน `.env.example`/compose คือ `172.30.0.20` อยู่แล้ว แต่ถ้า host ไหน override ค่านี้ทับ ต้องใส่ `.20` กลับเข้าไปด้วย ไม่งั้นผ่าน nginx แล้วไปตายที่ guard เงียบ ๆ) · **ข้อควรระวังเรื่อง network recreate:** เหมือนกับ api-1..3 ทุกตัว — ถ้า network `srisurart-pos_default` ถูกสร้างใหม่ (ดูแถว "ครั้งเดียว: network สร้างก่อน `ip_range`" ด้านล่าง) `platform-ui` จะเสีย `ipv4_address` ไปด้วย แล้วกลายเป็น 403 เงียบ ๆ ที่ nginx โดยไม่มี error ชัดเจนว่าเพราะอะไร — เช็คด้วย `docker inspect "$(docker ps -qf name=srisurart-pos-platform-ui)" --format '{{(index .NetworkSettings.Networks "srisurart-pos_default").IPAddress}}'` (compose ไม่ได้ตั้ง `container_name` ชื่อจริงคือ `srisurart-pos-platform-ui-1` · ต้องใช้ `index` เพราะ Go template อ่าน `-` ในชื่อ network แบบ `.a.b` ไม่ได้) ว่ายังเป็น `172.30.0.20` อยู่หลัง network recreate ทุกครั้ง · **วัดแล้ว 2026-09-27 (review PR4, stack แยก subnet 172.31.247.0/24, Docker Desktop 27.3 / compose 2.30):** ผ่าน port 3200 ของ host → platform-ui เห็น `$remote_addr` = gateway (`.1`) → login + `GET /tenants` = 200 (XFF ปลอมจาก browser ถูกเขียนทับ ยัง 200) · container อื่น → `https://nginx/api/v1/platform/` = 403 ที่ nginx · container อื่น → `.20:80` = 403 ที่ platform-ui · container อื่น → gateway `:3200` = connection refused (publish แค่ loopback) · ตรงเข้า api `:3000` ด้วย XFF rightmost `203.0.113.9` (หรือ `127.0.0.1, 203.0.113.9`) = 403 `PLATFORM_IP_FORBIDDEN` ที่ guard · บน Linux (`mob04`, docker-proxy/iptables จริง) **ยังไม่ได้วัด** (**แก้ 2026-09-30:** วัดบน `mob04` แล้ว — 403 ทั้งที่ nginx และที่ guard, #443 comment 5913452241) · 🔴 platform-ui trust `ca.crt` (CA ส่วนตัวของ `certgen`, §5 "TLS") + `proxy_ssl_name localhost` (**แก้ 2026-10-03** — เดิม trust `server.crt` ตรง ๆ) — ถ้าเปลี่ยน volume `certs` เป็นใบจาก CA อื่น หรือเอา `DNS:localhost` ออกจาก SAN ใน `certgen.sh` platform-ui จะ 502 ต้องแก้ `nginx.conf` ของ platform-ui พร้อมกัน · แอดมินทุกคนที่เข้าผ่านหน้าเว็บใช้ bucket login `platform:ip:172.30.0.20` (10 ครั้ง/60 วิ) ร่วมกัน — คนหนึ่งพิมพ์ผิดรัว ๆ ทำให้คนอื่น 429 ไปหนึ่งนาที |
| rollback | 🔴 **ทั้งแบบอัตโนมัติและแบบ Actions ต้องมี self-hosted runner (#67) บน VM — runner ติดตั้งแล้ว 2026-09-30 (เดิม 0 runner, 2026-09-23) · **แก้ 2026-09-30:** rollback พิสูจน์ด้วย run จริงแล้วทั้งสองทาง — มือ (`workflow_dispatch`, run `36687687309`) และอัตโนมัติเมื่อ readiness ล้ม (run `36720675552`, run แดง) · กลไกอัตโนมัติคือ `pos-deploy` รัน playbook ของ release ก่อนหน้าซ้ำ **ไม่ใช่** `rescue:` ของ Ansible (readiness พึ่ง `redis-cache` แต่ `/health/live` ไม่พึ่ง) · **ทางสำรองที่พิสูจน์ได้แน่นอน — playbook ด้วยมือ:** สร้าง `git worktree` สะอาดของ SHA เก่า (playbook + config ที่ copy ขึ้น VM มาจาก checkout ที่รัน ไม่ใช่จาก image — ใช้ checkout ปัจจุบันจะได้ compose/`nginx.conf` ของวันนี้คู่ image เก่า) แล้วรัน `deploy.yml` จาก worktree นั้นเป็น user **`deploy`** ด้วย `-e image_tag=<SHA เก่า> -e force_redeploy=true` (`force_redeploy` ใส่เสมอ — ไม่ใส่แล้ว SHA ที่ตรง `.current_sha` จะจบที่ §6 ข้อ 1) · ยืนยันด้วย `/opt/pos/.current_sha` + `GET /health/ready` · ขั้นเต็ม: `docs/handoff_log/ticket-343-vm-deploy.md` §8 (และ `docs/tutorial/VM-dploy-full-stack-tutorial.md` เมื่อ PR #499 merge) · **เมื่อมี runner แล้ว:** **อัตโนมัติ** เมื่อ playbook fail หรือเกิน 20 นาที (`pos-deploy` deploy SHA ใน `.current_sha` ซ้ำด้วย `-e force_redeploy=true`, run ยังแดง — §6.1) · **มือ:** Actions → *Deploy (demo)* → Run workflow (branch `main`) → `image_tag` = SHA ก่อนหน้า (ต้องอยู่บน `main`, ใหม่กว่า #233 และมี image ครบทั้งสองบน GHCR) · **แก้ 2026-09-23:** rollback ด้วยมือผ่าน Actions ก็ต้องรอ `NuimanLP` approve เหมือนกัน (environment `demo`, #366) · schema ไม่ถอย · ถ้า runner offline หรือ release ปลายทางเก่ากว่า `force_redeploy`: ใช้ทาง playbook ด้วยมือข้างต้น |
| 🔴 **rollback ข้าม release alerting** (ไป SHA ก่อน Gatus/Grafana alerting 2026-10-13 — `deploy.yml` เก่า) | `deploy.yml` เก่าไม่รู้จัก `gatus`: ไม่ `--remove-orphans`, `rm -sf` ไม่รวม gatus, ลบไฟล์ที่หายจาก repo เฉพาะใต้ `deploy/prometheus`+`deploy/grafana` → container `gatus` ค้างรันต่อ (ยังส่ง Discord) · node-exporter ถูก recreate **ไม่มี** textfile collector และ Prometheus ไม่มี job `gatus` · `pos-alerts.yml` ถูกลบจาก VM แต่ **Grafana ไม่ลบ rule ที่ provision จากไฟล์เมื่อไฟล์หาย** → "Gatus down" + "backup stale" (no data = Alerting) แจ้งทุก 4 ชม. · **เก็บกวาด (user `deploy`, หลัง rollback เสร็จ):** (1) `docker ps -a --filter label=com.docker.compose.service=gatus` แล้ว `docker rm -f <ชื่อนั้น>` (ปกติ `srisurart-pos-gatus-1`) · (2) เขียน `/opt/pos/deploy/grafana/provisioning/alerting/rollback-delete-rules.yml` (0644): `apiVersion: 1` + `deleteRules:` ทีละ `- orgId: 1` / `uid: <uid>` ครบ 10 uid ใน `pos-alerts.yml` (`pos-api-instance-down`, `pos-node-exporter-down`, `pos-gatus-down`, `pos-api-5xx-ratio`, `pos-api-p95-latency`, `pos-db-pool-waiting`, `pos-api-restart-loop`, `pos-root-disk-full`, `pos-memory-low`, `pos-backup-stale`) แล้ว `docker restart "$(docker ps -q --filter label=com.docker.compose.service=grafana)"` → Alerting → Alert rules ว่าง · ⚠️ **ห้ามลบผ่าน provisioning API** — Grafana 11.2 ปฏิเสธการลบ rule ที่ provenance = `file` ทั้งแบบมีและไม่มี `X-Disable-Provenance` (`DeleteAlertRule` ใน `pkg/services/ngalert/provisioning/alert_rules.go`) · contact point/policy ที่ค้าง ไม่มี rule ก็ไม่ส่งอะไร · deploy ไปข้างหน้าครั้งถัดไปลบไฟล์ `rollback-delete-rules.yml` เอง (ไม่อยู่ใน repo) แล้ว provision rule กลับครบ · ทางเลือก: ยอมรับเสียงเตือนไว้จนกว่าจะ deploy ไปข้างหน้า — บอกทีมก่อน |
| runner ของ deploy offline / ต้องลงใหม่ | §6.2 ข้อ 4–6 · job ที่รอ runner ค้างในคิว (ไม่ fail ทันที) — ดูใน Actions |
| 🔴 **ครั้งเดียว: network สร้างก่อน `ip_range` (#148)** | `docker-compose.yml` เพิ่ม `ip_range: 172.30.0.128/25` + `gateway: 172.30.0.1` ให้ network `default` (IP คงที่ `.11–.13` อยู่นอกช่วง dynamic) · Docker เปลี่ยน IPAM ของ network ที่มี container ต่ออยู่ไม่ได้ — วัดกับ compose v5.0.2: `run --rm` สลับ network ใต้ container ที่รันอยู่แล้วต่อกลับ**โดยไม่มี `ipv4_address`** (api-N เสีย `.11–.13` → Nginx ไม่มี upstream) ส่วน `up -d <บาง service>` หยุด service นั้นแล้ว error · `deploy.yml` จึงเช็ค `srisurart-pos_default` ก่อนแตะอะไรและ **fail ทันที**ถ้ายังไม่มี `ip_range` · ทางแก้ (POS ดับสั้น ๆ, volume ไม่หาย — **ห้าม `-v`**): บน VM `cd /opt/pos && IMAGE_TAG=$(cat .current_sha) docker compose -f docker-compose.yml -f vm.override.yml down --remove-orphans` (orphans = container monitoring) แล้วรัน `deploy.yml` ด้วย **SHA ใหม่** ทันที — SHA เดิมจบที่ข้อ 1 ของ §6 และไม่ start อะไรเลย (ถ้าจำเป็นต้องใช้ SHA เดิม ใส่ `-e force_redeploy=true`) · เครื่อง dev ที่รัน stack อยู่: `docker compose down` (ไม่ใส่ `-v`) ครั้งเดียวใน `server/` · VM ที่ยังไม่เคยมี network นี้ผ่านเช็คเอง |
| 🔴 **etcd ไม่มี auth บน VM ที่ deploy ก่อน fix `etcd-init`** | บั๊กเดิม: `deploy.yml` ไม่เคย copy `server/docker/etcd/etcd-init.sh` ไป VM → Docker สร้าง path bind mount นั้นเป็น**ไดเรกทอรีว่างของ root** (`/opt/pos/docker/etcd/` ก็เป็นของ root) → `etcd-init` รัน `sh <ไดเรกทอรี>` แล้ว **exit 0 ไม่มี log** → auth ไม่เคยเปิด (ใครอยู่บน compose network อ่าน/เขียน etcd ได้) และ `up -d` ไม่รอ one-shot job จึงเขียวตลอด · **ตรวจ** (บน VM): `ls -la /opt/pos/docker/etcd` (`etcd-init.sh` ต้องเป็น**ไฟล์** `-rwxr-xr-x deploy`, ไม่ใช่ `d… root`) · `cd /opt/pos && IMAGE_TAG=$(cat .current_sha) docker compose -f docker-compose.yml -f vm.override.yml logs etcd-init` (บั๊ก = ว่างเปล่า) · `docker run --rm --network srisurart-pos_default curlimages/curl:8.16.0 -sS -X POST http://etcd:2379/v3/kv/range -d '{"key":"Lw=="}'` ต้องได้ `user name is empty` (บั๊ก = ได้ `{"header":…}`) · **fix ทำเองตอน deploy ถัดไป ไม่ต้องทำมือ:** เจอ `etcd-init.sh` เป็นไดเรกทอรี → `rmdir` มันกับ `docker/etcd` ผ่าน container root (user `deploy` ไม่มี sudo; `rmdir` ลบแค่ไดเรกทอรีว่าง มีของอื่นอยู่ = fail ดัง ๆ แทนการลบ) → สร้าง `docker/etcd` ของ `deploy` → copy สคริปต์ 0755 → `run --rm etcd-init` เปิด auth + seed key → assert anonymous ถูกปฏิเสธ · deploy ด้วย **SHA ใหม่** (SHA เดิมจบที่ข้อ 1 ของ §6 — หรือใส่ `-e force_redeploy=true`) · ถ้า `etcd-init` fail ด้วย `root cannot authenticate` = รหัสใน volume ไม่ตรง `ETCD_ROOT_PASSWORD` ใน `.env` (§8) — ไม่ใช่บั๊กนี้ · 🟢 **แก้ 2026-09-30:** fix นี้รันบน `mob04` แล้วตั้งแต่ deploy แรกของ runner — auth เปิดและพิสูจน์ทั้งสองทาง, #365 ปิดแล้ว (ข้อความ 2026-09-23 ต่อจากนี้เป็นสถานะเดิม) · 🔴 **แก้ 2026-09-23 (#365 ยังเปิด):** fix นี้**ยังไม่เคยรันบน `mob04`** เพราะยังไม่มี deploy ไหนถึง VM — บน VM `etcd-init.sh` ยังเป็นไดเรกทอรีของ root และ auth ยังไม่เปิด · ทุก AC ของ #365 ต้องพิสูจน์บน VM (ทำรอบเดียวกับ #343) · AC1 ต้องพิสูจน์**สองทาง**: คำสั่งที่ใช้รหัสผ่านสำเร็จ **และ** คำสั่งที่ไม่ใส่รหัสถูกปฏิเสธ — `etcd-init` exit 0 ไม่ใช่หลักฐาน · รหัสใน `.env` ไม่ตรงกับที่ volume `etcd-data` bake ไว้จะโผล่เป็น "service ไม่เขียว" ไม่ใช่ข้อความเรื่องรหัสผ่าน · ทางรีเซ็ตโดยไม่เสียข้อมูลคือ `etcdctl user passwd root` (**ห้าม `down -v`**) แต่ยังไม่มีลำดับคำสั่งที่รันได้จริง |
| VM พัง/ย้ายเครื่อง | เครื่องใหม่ + `provision.yml` + `deploy.yml` — ข้อมูลใน volume ของ Postgres **ไม่ได้ย้ายตาม** (demo ไม่มีข้อมูลจริง; production ต้องมีแผน backup ก่อน — กลไก offsite upload มีแล้วในโค้ด แต่**ยังไม่เปิดใช้งานจริงบน VM ไหนเลย** ดู §7a) |
| 🔴 **`nginx.conf` เปลี่ยนแล้วไม่มีผลตอน deploy (#249, กลไกเดียวกับ #148)** | `nginx.conf` เป็น single-file bind mount · `ansible.builtin.copy` เขียนไฟล์ temp แล้ว rename ทับ — inode ใหม่ path เดิม — ส่วน container ที่รันอยู่ mount ค้างที่ inode ตอน start จึง**ไม่เห็น**ไฟล์ใหม่เลย; `up -d --no-deps nginx` เป็น no-op เพราะ compose service definition ไม่เปลี่ยน และ `nginx -s reload` ก็ช่วยไม่ได้เพราะ reload อ่านผ่าน mount เดิม (พิสูจน์กับ bind mount ของ Linux จริงใน `docker:27-dind` — bind mount ของ Docker Desktop บน Windows host path **ไม่โชว์บั๊กนี้** เพราะ resolve ด้วย path ไม่ใช่ inode ปักหมุด ห้ามใช้เป็น local repro) · **fix (merge แล้ว, #249):** `deploy.yml` แยก task "Restart worker and bull-board" ออกจาก Nginx แล้วเพิ่ม "Validate the copied Nginx configuration" (`docker compose run --rm --no-deps nginx nginx -t` ในคอนเทนเนอร์แยกทิ้ง ไม่แตะตัวที่รันอยู่ — config พังจะ fail deploy โดย Nginx เดิมยังเสิร์ฟอยู่) ตามด้วย "Recreate Nginx so it loads the copied config" (`up -d --no-deps --force-recreate nginx` **ทุกครั้ง** ไม่ใช่แค่ตอน copy เปลี่ยนไฟล์ในรอบนั้น — เหตุผลเดียวกับ #148: รอบที่ copy แล้ว fail งานถัดไป (เช่น health check ของ rolling restart) รอบต่อไป copy จะไม่เห็นความต่างและถ้า gate ด้วย "เปลี่ยนไหม" จะข้าม Nginx ตลอดไป) · **ผลข้างเคียงที่ยอมรับ:** Nginx blip สั้น ๆ ทุก deploy แม้ `nginx.conf` ไม่เปลี่ยน (§6 ย่อหน้า "ข้อจำกัดที่รู้แล้วยอมรับ") |
| กู้ฐานข้อมูลหลัง migration เสีย (เพิ่ม 2026-10-13; เก็บ 30 วัน เจ้าของรับรอง 2026-10-18) | ไฟล์: `/opt/pos/backups-pre-migrate/pos_backup_<ts>.sql.gz` (+ `.sha256`) — dump ที่ `deploy.yml` ทำไว้ทันทีก่อน `migrate` ใน deploy ที่มี migration ค้าง (§6 ข้อ 3b), เก็บ 30 วัน · **การกู้ = เจ้าของตัดสินเท่านั้น (ไม่ใช่ rollback อัตโนมัติ)**: ยอดขาย/สต็อก/ลูกค้าที่เขียนหลัง dump **หายหมด** · deploy ที่ไม่มี migration ค้างไม่สร้าง dump · dump นี้อยู่บนดิสก์ VM เดียวกัน ไม่ออกนอกเครื่อง (PC pull ของ #363 ดึงเฉพาะ `/opt/pos/backups` — §7a.1) · ขั้นตอน: `gzip -t` + `sha256sum -c` → `restore-db.sh <ไฟล์>` (PR #741: ไม่มี argument `target_database` แล้ว · หยุด `api-1..3`/`worker`/`bull-board` เองก่อน DROP และเปิดคืนหลังตรวจผ่าน — ถ้าล้มจะปล่อยไว้หยุดและพิมพ์คำสั่ง start ให้ · ใช้กับ docker compose เท่านั้น และต้องเป็นตัวจาก release ที่มี #741 — CD ไม่อัปเดต `/opt/pos/scripts` ให้ ตรวจ sha256 ของ `/opt/pos/scripts/restore-db.sh` เทียบ `main` ก่อน ถ้ายังเป็นตัวเก่าให้ `stop api-1 api-2 api-3 worker bull-board` เอง) → deploy release **ก่อนหน้า**ด้วย `-e force_redeploy=true` (code เก่าบน schema เก่า) · ห้าม `down -v` · **แก้ 2026-12-29:** ตัวเดิมจบด้วย `compose start` ซึ่งล้มบนทุก host ที่ deploy ด้วย playbook (`missing dependency migrate`) แล้วทิ้งร้านไว้ดับ — ตัวใหม่ใช้ `up -d --no-deps` และกู้ `pos_images_<ts>.tar.gz` / `pos_sale_photos_<ts>.tar.gz` ที่อยู่ข้าง dump ให้ด้วย (รายละเอียด + คำสั่งแก้มือสำหรับตัวเก่า: `docs/rules/ci-cd-deploy.md` "Restore") |
| ตรวจว่า deploy ถึง VM จริงไหม (เพิ่ม 2026-09-23) | ดู `/opt/pos/.current_sha` บน VM เท่านั้น — run สีเขียวของ *Deploy (demo)* อาจมีแค่ `resolve release` ที่รัน (§6.1) · run `ansible-playbook --check` ก็ไม่ใช่หลักฐาน (§6) |
| แก้ `.env` บน VM ด้วยมือ (เพิ่ม 2026-09-23) | ตรวจทุกคีย์ด้วย `grep -c '^KEY='` (มี `^` เสมอ — `grep -c KEY` นับบรรทัดที่*มี*ชื่อนั้น คีย์ที่ติดท้ายบรรทัดก่อนเพราะไม่มี newline จะดูเหมือนมี แต่ Compose ยังบอกว่าขาด) และเติมบรรทัดว่างก่อน append (`provision.yml` เติม newline ท้ายไฟล์ให้เองแล้วตั้งแต่ 2026-09-28 — แต่ `.env` ที่เขียนก่อนหน้านั้นยังไม่มี จนกว่าจะรัน `provision.yml` ใหม่ ครั้งแรกที่รันใหม่จึงขึ้น `changed` หนึ่งครั้ง เป็นเรื่องปกติ) · `pgdata`/`etcd-data`/`nginx-auth` bake secret ไว้ตอน bootstrap ครั้งแรก — เปลี่ยนรหัสใน `.env` ไม่ re-key volume เดิม และการ re-key เป็นการตัดสินใจของเจ้าของ ไม่ใช่ขั้นที่ทำเองได้ |
| เพิ่ม required check | **อย่า** — ต่อ job ใหม่เป็น `needs:` ของ status job แทน (§4) |
| bump base image | base ถูก pin ด้วย digest และ Dependabot ตั้งเป็น **security-only** จึงไม่มีอะไรมาอัปเดตให้เอง — **CVE ที่ประกาศทีหลังจะทำให้ gate แดงตอน push ขึ้น `main` ครั้งถัดไป ซึ่งมักเป็น commit ที่ไม่เกี่ยวกับ image เลย** คนที่เจอบิลด์แดงจึงไม่ใช่คนก่อเหตุ · แก้ด้วยการ**เปลี่ยน digest**: `docker buildx imagetools inspect node:24-alpine` (Node 24 ตั้งแต่ 2026-10-23) แล้ววาง index digest ลงทั้งสอง `FROM` ใน `server/Dockerfile` → Trivy ใน CI เป็นคนตัดสิน · **ห้ามแก้ด้วย `.trivyignore` หรือไฟล์ยกเว้นใด ๆ** (ADR-0013) |

---

## 7a. Offsite backup upload — กลไกพร้อมแล้ว แต่ยังไม่เปิดใช้งาน (#363, 2026-09-21)

`deploy/scripts/backup-db.sh` (Slice 23 / #288) เดิมจบที่ prune ในเครื่อง — ไฟล์ backup ไม่เคยออกนอก VM
เลย แม้ #288 จะปิดไปแล้ว (พบตอนทำ #346, เปิดเป็น #363) สคริปต์เพิ่ม**ขั้น upload ที่เสียบปลายทางได้**
(`offsite_upload()`) ผ่าน `rclone` — เลือก `rclone` เพราะครอบคลุม**ทั้งสามตัวเลือกที่ #363 AC1 ให้เจ้าของ
เลือก**อยู่แล้วในตัวมันเอง (remote เดียวกันของ rclone ตั้งเป็น Supabase Storage, bucket S3-compatible ใด
ก็ได้, หรือ SFTP ไปเครื่องในคณะ ก็ได้ทั้งหมด) โดยตัว `backup-db.sh` เองไม่ต้องรู้ความต่าง — ปลายทาง
เปลี่ยนแค่ที่ `rclone.conf` เท่านั้น ไม่ต้องแก้สคริปต์

> 🔴 **แก้ 2026-09-23 — ปลายทางและสถานะงานเปลี่ยนแล้ว (มติเจ้าของ 2026-09-22):**
> * **ปลายทาง = NAS ของร้านเอง ไม่ใช่ cloud** (Supabase/S3 ในย่อหน้าบนและตัวอย่าง `supabase-backup:` ด้านล่างล้าสมัย) —
>   cloud ต้องผ่าน FortiGate ตัวเดียวกับที่เคยตัด `ghcr.io` (คลี่คลาย 2026-09-29)
> * **protocol ยังไม่ settle:** เลือก SFTP ไปแล้วแต่งานวิจัยล้มมัน — Synology **BeeStation รัน BSM ไม่ใช่ DSM และไม่มี SSH/SFTP
>   ที่ใช้ได้** · ทางเลือกที่เหลือ: backend `smb` ของ rclone กับ BeeStation หรือซื้อ NAS ที่รัน DSM (DS-series) เพื่อใช้ SFTP ·
>   หลักฐาน + ตัวอย่าง config ทั้งสองแบบ: [`research-363-sftp-nas-offsite.md`](../handoff_log/research-363-sftp-nas-offsite.md)
> * **พักงานไว้จนหลังเดโมบน `mob04` (เจ้าของ 2026-09-22)** — #363/#288 ยังเปิด แต่ถอด `ready-for-agent` จาก #288 แล้ว **ห้ามเริ่ม**
>   (#343 → #344 มาก่อน) · ผลที่ยอมรับโดยรู้ตัว: **ไม่มี backup ใดออกนอก VM เลยระหว่างนี้** — ดิสก์ `mob04` ตาย = demo tenant หาย ·
>   ห้ามเขียนว่า "backup พร้อมแล้ว" ที่ไหนทั้งนั้น
> * เมื่อกลับมาทำ: #363 ถือเส้น offsite ทั้งหมด (เลือก protocol → **พิสูจน์เส้นทางเครือข่ายจาก `mob04` ไปร้านก่อนสร้าง credential
>   ใด ๆ** → credential → ติดตั้ง `rclone` → upload จริงครั้งแรก → กู้จากสำเนานอก VM) · #288 เป็น parent ปิดทีหลังตามหลักฐานของ #363

**ตัวแปร env ใหม่ (ไม่ตั้ง = offsite ปิดโดย default):**

| ตัวแปร | ใช้ทำอะไร |
|---|---|
| `BACKUP_RCLONE_REMOTE` | `remote:path` ของ rclone เช่น `supabase-backup:pos-backups/mob04` — ไม่ตั้ง = offsite **ปิด** |
| `BACKUP_RCLONE_CONFIG` | path ไปยังไฟล์ credential ของ rclone (`rclone.conf`) — **ต้องอยู่นอก repo เสมอ**, mode `0600`; ไม่ตั้ง = ใช้ที่ rclone หาเองตามปกติ (`$HOME/.config/rclone/rclone.conf`) |

🔴 **`BACKUP_RCLONE_REMOTE` ต้องเป็นชื่อ remote ที่นิยามไว้ใน `rclone.conf` เท่านั้น**
(`ชื่อ:path`) — ห้ามใช้ "connection string" แบบใส่ค่าในบรรทัดเดียวของ rclone
(`:s3,access_key_id=…,secret_access_key=…:bucket`) เพราะค่านั้นคือ secret และตัวแปรนี้ถูก log ·
สคริปต์ป้องกันไว้ชั้นหนึ่งแล้ว (`OFFSITE_LABEL` ตัดทุกอย่างหลัง `,` ตัวแรกออกก่อน echo) แต่อย่าพึ่ง
ชั้นนั้นแทนการตั้งค่าให้ถูกตั้งแต่ต้น

ไม่มี credential ตัวไหนอยู่ใน repo หรือใน `.env.example` — `rclone.conf` ตั้งอยู่บนดิสก์ VM เท่านั้น
(เจ้าของสร้างเอง เมื่อเลือกปลายทางแล้ว) และสคริปต์ log แค่**ชื่อ** remote (`BACKUP_RCLONE_REMOTE`) ไม่ log
เนื้อหาไฟล์ credential

**🔴 offsite upload เป็น "ของเสริม" ไม่ใช่ข้อบังคับ (คำสั่งเจ้าของ 2026-09-21 — แก้พฤติกรรมเดิมของ PR #372):**
สรุปเป็น 3 สถานะ

| สถานะ | log | exit code |
|---|---|---|
| **ยังไม่ตั้งค่า** (`BACKUP_RCLONE_REMOTE` ไม่ได้ตั้ง/ว่าง) — สถานะจริงบน `mob04` ตอนนี้ | `::warning::` บรรทัดเดียวบอกว่า offsite ปิดอยู่ | **0** |
| **ตั้งค่าแล้วและ upload สำเร็จ** | `-> Offsite upload confirmed (…)` + เขียน marker `.uploaded` | **0** |
| **ตั้งค่าแล้วแต่พัง** (ไม่มี `rclone` / `BACKUP_RCLONE_CONFIG` ชี้ไปไฟล์ที่ไม่มี / `rclone copyto` fail) | `::error::OFFSITE BACKUP FAILED — …` | **ไม่ใช่ 0** |

ทั้งสามสถานะ dump + checksum ในเครื่องยังสำเร็จและถูกเก็บไว้ตามเดิม

เหตุผลที่สถานะ "ยังไม่ตั้งค่า" **ไม่** fail (เดิมใน PR #372 มันเป็น `::error::` + exit ไม่ใช่ 0):
cron รายคืนบน `mob04` จะแดงทุกคืนตั้งแต่วันนี้ไปจนถึงวันที่เจ้าของเลือกปลายทาง ซึ่งสอนให้ทุกคนเลิกอ่าน
`backup-cron.log` — แย่กว่าการเตือนตรง ๆ แล้ว exit 0 · ส่วนครึ่งที่ยัง**ต้องดังและ fail** คือ "ตั้งค่าแล้ว
แต่พัง" เพราะปลายทางที่ตั้งค่าไว้แล้วล้มเหลวเงียบ ๆ คือบั๊กที่ #363 มีอยู่เพื่อจับ — ห้ามผ่อนครึ่งนี้
("ยังไม่ตั้งค่า" เข้าถึงได้จากเงื่อนไข `BACKUP_RCLONE_REMOTE` ว่างเท่านั้น ทางอื่นทั้งหมดผ่าน
`offsite_upload()` จึงไม่มีทางที่ปลายทางที่ตั้งค่าแล้วจะถูก "ข้ามเงียบ ๆ") · วันนี้ไม่มีอะไร page เมื่อ
backup fail อยู่แล้ว (#346)

**local prune ปลอดภัยขึ้นด้วย:** ตราบใดที่ `BACKUP_RCLONE_REMOTE` ยังไม่ตั้ง prune ทำงานแบบเดิมทุกประการ
(ตัดตามอายุ, ไม่เปลี่ยนพฤติกรรมเดิมก่อน #363) — เมื่อไหร่ตั้งค่าแล้ว prune จะลบเฉพาะไฟล์ที่มี marker
`*.sql.gz.uploaded` (สร้างหลัง upload สำเร็จเท่านั้น) ไฟล์เก่าที่ยัง upload ไม่สำเร็จจะถูก**เก็บไว้**พร้อม
`::warning::` แทนการลบทิ้งเงียบ ๆ — นี่คือประเด็นหลักที่ #363 ชี้ไว้ ("local prune ต้องไม่ลบ dump ที่ upload
ยังไม่สำเร็จ") · ข้อยกเว้นเล็ก ๆ ในโหมด "ยังไม่ตั้งค่า": prune ตามอายุลบ marker `*.sql.gz.uploaded` ที่
ค้างจากรอบที่เคยตั้งค่าไว้ด้วย (ลบพร้อม dump ของมัน) ไม่ให้ marker กำพร้าค้างในโฟลเดอร์ตลอดไป — marker
ไม่มีอยู่ก่อน #363 จึงยังนับว่า "prune เหมือนก่อน #363"

🔴 **วันแรกที่เปิด offsite ใช้จริง ต้องเก็บกวาดด้วยมือหนึ่งครั้ง:** dump เก่าที่เกิดในช่วง "ยังไม่ตั้งค่า"
ไม่มี marker และจะไม่ได้ marker ย้อนหลัง (upload ทำเฉพาะไฟล์ของรอบนั้น) จึงถูก**เก็บไว้เลยกำหนด
retention พร้อม `::warning::` ตลอดไป** — เมื่อเปิด offsite แล้วให้เจ้าของ upload ไฟล์เก่าด้วยมือ
(`rclone copy`) หรือลบทิ้งเองครั้งเดียว ไม่ใช่บั๊กของสคริปต์แต่เป็นผลของกฎ "ไม่ลบสิ่งที่ยัง confirm ไม่ได้"

**พิสูจน์แล้วด้วย dry-run ในเครื่อง dev** (stub `rclone` ที่ทำ `copyto` จริงไปยังโฟลเดอร์ปลอมแทนปลายทาง —
ไม่ใช่ปลายทางจริง เพราะยังไม่มี credential ตามคำสั่งเจ้าของ) ครบ 4 สถานการณ์ — รันซ้ำทั้งหมดอีกครั้งตอนแก้
ให้เป็น optional (2026-09-21): **ยังไม่ตั้งค่า (exit 0** + `::warning::` บรรทัดเดียว, backup ในเครื่อง
ยังอยู่**)** · ตั้งค่าแต่ไม่มี `rclone` ติดตั้ง (exit 1) · ตั้งค่าแล้ว upload ล้มเหลว (exit 1, ไม่มี marker,
ไฟล์เก่าที่ยังไม่ confirm ไม่ถูกลบ) · ตั้งค่าแล้วสำเร็จ (exit 0, มี marker, prune ลบเฉพาะของเก่าที่ confirm
แล้ว) — คำสั่งและ output เต็มของรอบ optional อยู่ใน **PR #377** (branch `fix/363-offsite-optional` ถูกลบแล้ว — แก้อ้างอิง 2026-09-23) (รอบแรกอยู่ใน PR #372
ซึ่งสถานการณ์ที่ 1 ยังเป็น exit 1 — อ่านรอบใหม่เป็นหลัก)

🔴 **ยังไม่ได้ทำ (เปิดค้างไว้ตามคำสั่งเจ้าของ 2026-09-21 — ห้ามอ้างว่าทำแล้ว):**
- เจ้าของยังไม่เลือกปลายทางจริงและยังไม่สร้าง credential (#363 AC1) — **แก้ 2026-09-23:** ปลายทางเคาะแล้วว่าเป็น NAS ของร้าน
  (2026-09-22) แต่ protocol ยังไม่เคาะและยังไม่มี credential จึง AC1 ยังไม่ติ๊ก · งานพักไว้จนหลังเดโม (กล่องด้านบน)
- ยังไม่มี upload จริงออกนอก VM สักครั้ง (#363 AC2) — บน `mob04` วันนี้ `BACKUP_RCLONE_REMOTE` ไม่ได้ตั้ง
  ค่า cron จึง exit 0 พร้อม `::warning::` ทุกคืนจนกว่าเจ้าของจะตั้งค่า (ตั้งใจ — ดูตาราง 3 สถานะบน)
  ⚠️ แปลว่า `backup-cron.log` ที่ "เขียว" **ไม่ได้**หมายความว่า backup ออกนอก VM แล้ว — ต้องอ่าน
  บรรทัด `::warning::`/`::error::` ประกอบ
- ยังไม่มีการกู้จริงจากสำเนานอก VM (#363 AC3) — เมื่อมีปลายทางจริงแล้ว วิธีกู้คือ
  `rclone copy <remote>/<ไฟล์> .` แล้วรัน `restore-db.sh` ตามเดิม (`restore-db.sh` ไม่ต้องแก้โค้ดเพิ่ม)
- `rclone` ต้องถูกติดตั้งบน `mob04` เอง (เช่น `apt install rclone`) — `provision.yml`/`deploy.yml` ยังไม่ได้
  เพิ่ม package นี้ (ยังไม่จำเป็นเพราะ offsite ยังไม่เปิดใช้งาน)

อ่านคู่กับ §7 (runbook แถว "VM พัง/ย้ายเครื่อง")

### 7a.1 สำเนานอก VM ด้วย PC ดึงเอง (มติเจ้าของ 2026-10-18 — ใช้แทน rclone จาก `mob04` ระหว่างนี้)

PC Windows ของเจ้าของ**ดึง**backup จาก `mob04` มาเก็บที่ `D:\Beestation\Sri_POS\ops\backups\mob04\YYYY-MM\` (นอก repo; เดือนตามเวลาในชื่อไฟล์) ซึ่งอยู่ใต้โฟลเดอร์ที่
Synology BeeStation ของร้านซิงก์ไว้ — สำเนานอก VM จึงไปอยู่บน BeeStation ผ่านการซิงก์ของมันเอง · `offsite_upload()`/rclone ใน
`backup-db.sh` **ไม่ถูกแตะ** และยังปิดอยู่ (`BACKUP_RCLONE_REMOTE` ไม่ตั้ง)

**ops root เดียว (มติเจ้าของ 2026-10-18):** ทุกอย่างของเครื่องมือฝั่ง PC อยู่ใต้ `D:\Beestation\Sri_POS\ops\` (ซิงก์ขึ้น NAS ทั้งหมด
รวม `secrets\` — เจ้าของยอมรับ): `bin\` สำเนาสคริปต์ที่ task รัน + `pos-ca.crt` · `config\` · `secrets\` `webhook.txt` + สำเนา `*.env` (ACL เฉพาะ owner) ·
`logs\` `watchdog.log`/`pull.log`/`ssh.err` · `state\` `watchdog.json`/`pull.json` · `backups\mob04\YYYY-MM\` (ACL เฉพาะ owner) · `README.txt`
(โครงสร้าง: `deploy/scripts/pc-ops-layout.ps1`) · สคริปต์รับ `-OpsRoot` (default `$env:SRISURART_OPS_ROOT` ซึ่ง installer ตั้งให้ user ไว้ ไม่งั้น `D:\Beestation\Sri_POS\ops`;
installer ใส่ root จริงลง argument ของ task) · installer สั่ง `attrib +P -U` กับ `bin\`/`secrets\`/`state\` ("เก็บไว้ในเครื่องเสมอ") เพราะ BeeStation
อาจเปลี่ยนไฟล์เป็น placeholder บนคลาวด์ แล้ว task ที่ต้องอ่านไฟล์นั้นล้มเมื่อ NAS/เน็ตไม่อยู่ · ห้ามใช้ `%LOCALAPPDATA%` (แอป MSIX ถูก virtualize — Task Scheduler มองไม่เห็น) ·
ย้ายจากโครงเดิม (`%USERPROFILE%\srisurart-ops\{watchdog,backup-pull}` + `D:\Beestation\Sri_POS\mob04-backups\`) ครั้งเดียวด้วย
`deploy/scripts/migrate-pc-ops.ps1` (ถอด task ก่อน แล้วรัน installer ทั้งสองซ้ำ; ตรวจ sha256 ทุกไฟล์ backup หลังย้าย, ลบโฟลเดอร์เดิมเมื่อว่างและผ่านหมด)

| ส่วน | รายละเอียด |
|---|---|
| สคริปต์ | `deploy/scripts/pc-pull-backups.ps1` + ตัวติดตั้ง `install-pc-pull-backups.ps1` (Scheduled Task `Srisurart mob04 backup pull`, ทุกวัน 11:00 + 20:00 เวลาไทย หลัง dump 03:00 / 12:00 UTC, รันชดเชยถ้าพลาด; `-Uninstall` ถอดได้) |
| การเชื่อมต่อ | ssh/scp ผู้ใช้ `deploy` ด้วย key ใน `~/.ssh` และตรวจ host key กับ `known_hosts` (`StrictHostKeyChecking=yes` ไม่ปิดเด็ดขาด) |
| การคัดลอก | อ่าน `*.sha256` ใน `/opt/pos/backups` → ชุดที่ยังไม่มีในเครื่องคัดลอกเป็น `.partial` → ตรวจ SHA-256 (`Get-FileHash`) ตรงกับ sidecar จึงเปลี่ยนชื่อ · ข้าม `.partial` บน VM |
| เก็บในเครื่อง | 30 วัน — ลบชุดเก่าต่อเมื่อมีชุดใหม่กว่าที่ verify แล้วอย่างน้อย 1 ชุด · การข้ามชุดที่ดึงแล้วและการลบตามอายุดูทุกโฟลเดอร์ `YYYY-MM` (โฟลเดอร์เดือนที่ว่างถูกลบ) |
| แจ้งเตือน | Discord (webhook ไฟล์เดียวกับ watchdog) ครั้งเดียวเมื่อล้มวันที่ 2 ติดกัน หรือชุดล่าสุดเก่ากว่า 26 ชม. และอีกครั้งเมื่อกลับมาปกติ · log `ops\logs\pull.log` · state `ops\state\pull.json` |
| สิทธิ์ | `ops\bin\`, `config\`, `secrets\`, `state\`, `backups\` เปิดให้เจ้าของเครื่องเท่านั้น (ข้อมูลลูกค้า — PDPA; ตั้งด้วย `icacls` เพราะ `Set-Acl` ใช้ไม่ได้บนไดรฟ์นี้) · ความเสี่ยงที่เหลือ: client ซิงก์ BeeStation รันเป็น owner ใครเขียน share บน NAS ได้ก็ยังแก้สคริปต์ใน `bin\` ที่ task รันได้ — ให้สิทธิ์เขียน NAS เฉพาะ owner |

🔴 **ข้อจำกัด/ข้อตัดสินใจ (อ่านก่อนอ้างว่ามีสำเนานอก VM):**
- **ทำงานเฉพาะตอน PC เปิดและต่อ VPN/Tailscale ถึง `172.30.58.20` ได้** — วันที่พลาดจะถูกดึงย้อนในรอบถัดไป · ไม่ตรวจว่า BeeStation ซิงก์ขึ้นจริงหรือดิสก์ PC เต็ม
- **อ่านอย่างเดียวบน `mob04` และ*ไม่*สร้าง `.uploaded` marker** — marker จะทำให้ prune ของ `backup-db.sh` เข้าใจว่ามีสำเนา offsite แล้วลบ dump ได้ ทั้งที่สำเนาบน PC ไม่ใช่การรับประกันฝั่ง VM จึงปล่อยให้ `mob04` prune ตามอายุเหมือนเดิม
- กู้คืน = คัดลอกชุด (`.sql.gz` + `.sha256`) กลับไป `/opt/pos/backups` บน VM แล้วใช้ `restore-db.sh <ไฟล์>` ตามปกติ (หยุด/เปิด api/worker/bull-board เอง, ไม่รับ `target_database` แล้ว — PR #741 · ใช้กับ docker compose เท่านั้น และต้องเป็นตัวจาก release ที่มี #741 — CD ไม่อัปเดต `/opt/pos/scripts` ให้ ตรวจ sha256 ของ `/opt/pos/scripts/restore-db.sh` เทียบ `main` ก่อน ถ้ายังเป็นตัวเก่าให้ `stop api-1 api-2 api-3 worker bull-board` เอง) — 2026-10-21 กู้ dump จากสำเนาบน PC/NAS ลง PostgreSQL ใหม่ (18.6 ใน WSL) สำเร็จ แถวครบ (บันทึกใน PR #741) แต่**ยังไม่เคยซ้อมกู้ลง host ใหม่ทั้งเครื่อง** (#363 AC3 ยังเปิด)
- ใบ #363/#288 ยังเปิดจนกว่าเจ้าของจะรับรองว่ากลไกนี้ใช้แทน AC เดิม · รายละเอียดและผลรันแรก: `docs/handoff_log/ticket-363-backup-offsite.md`

---

## 7b. ~~Uptime heartbeat — Healthchecks.io~~ (ปลดแล้ว 2026-10-13 → Gatus + Grafana alerting, §10.5)

🔴 **ปลดแล้ว 2026-10-13** — บัญชี Healthchecks.io ไม่ใช่ของทีม · `healthcheck-ping.sh` + เทสต์ถูกลบจาก repo, `provision.yml` ลบ cron
(ชื่อเดิม `state: absent`) และไฟล์ใน `/opt/pos/scripts/` · `HEALTHCHECKS_PING_URL` ไม่มีใครอ่านแล้ว — owner ลบออกจาก `DEMO_ENV_FILE`
และ `.env` ของ `mob04` · ของที่มาแทนอยู่ที่ **§10.5** · ข้อความข้างล่างเก็บไว้เป็นประวัติ

**สถานะ 2026-10-04 15:14 UTC:** ติดตั้งด้วยมือตามขั้น "ด้วยมือ" ข้างล่าง — สคริปต์ sha256 `77f79d62…` ตรงกับ
`origin/main` (`/opt/pos/scripts/healthcheck-ping.sh`, `deploy:deploy` 0755) · เพิ่มคีย์ใน `/opt/pos/.env`
ทาง stdin (ไม่ผ่าน argv; ไฟล์ยัง 0600 `deploy:deploy`, คีย์บรรทัดเดียว) · cron ของ `deploy` มีบรรทัด
`#Ansible: Srisurart POS Uptime Heartbeat` นำ · รันมือใน env แบบ cron → `rc=0` เงียบ (= ping ปกติ) · cron รอบแรก
15:20 UTC รันแล้ว ไม่มี log ใน `journalctl -t pos-healthcheck` (= ปกติ) · ยังไม่ได้ทดสอบเคส `/fail` บน VM
(ข้อ "ตรวจบน VM" ท้ายหัวข้อ) · 🔴 CD deploy ไม่อัปเดตสคริปต์ — แก้สคริปต์เมื่อไหร่ต้องติดตั้งซ้ำ

> ประวัติเท่านั้น: ตารางข้างล่างบรรยายของที่ **ถูกลบแล้ว** — `deploy/scripts/healthcheck-ping.sh` และ
> `deploy/scripts/test/healthcheck-ping.test.sh` ไม่อยู่ใน repo อีก, `provision.yml` ลบสคริปต์บน VM (`state: absent`) และ cron ให้

VM เป็นฝ่าย **ส่งสัญญาณออกไป** ทุก 5 นาที ถ้าสัญญาณหยุด Healthchecks.io แจ้งเตือน — จึงรู้ได้แม้ VM
ดับทั้งเครื่อง (ตัวเฝ้าที่รันบน VM เดียวกันทำไม่ได้)

| ส่วน | ที่อยู่ |
|---|---|
| สคริปต์ | `deploy/scripts/healthcheck-ping.sh` — เช็ก `https://127.0.0.1/health/ready` ผ่าน Nginx แล้ว ping `<URL>` (ผ่าน) หรือ `<URL>/fail` (ไม่ผ่าน พร้อมข้อความ error) |
| เทสต์ | `deploy/scripts/test/healthcheck-ping.test.sh` (stub `curl`, รันใน CI job `nginx-check`) |
| ติดตั้ง | `provision.yml` — copy สคริปต์ + cron `*/5` ของ user `deploy`; **CD deploy ไม่ติดตั้งให้** (เหมือน `backup-db.sh`) · หรือติดตั้งด้วยมือ (ด้านล่าง) |
| ค่า | `HEALTHCHECKS_PING_URL=` ใน `/opt/pos/.env` (ผ่าน `DEMO_ENV_FILE`) — **เป็นความลับ** ใครมี URL ก็ ping แทนได้ ห้าม commit · สคริปต์ส่ง URL ให้ `curl` ทาง config บน stdin (`-K -`) ไม่ใช่ argv — ไม่โผล่ใน `ps` ของ user อื่น · มีคีย์ซ้ำ = บรรทัดสุดท้ายชนะ (เหมือน Compose) |
| log | `sudo journalctl -t pos-healthcheck` |

3 สถานะ (กฎเดียวกับ offsite ของ `backup-db.sh`):

| สถานะ | ผล |
|---|---|
| ยังไม่ตั้ง `HEALTHCHECKS_PING_URL` | `::warning::` + exit 0 — ไม่ส่งอะไร **และไม่มีใครถูกแจ้งเมื่อ VM ดับ** |
| ตั้งแล้ว ส่งถึง | ping ผ่าน/`/fail` ตามผล `/health/ready` |
| ตั้งแล้ว ส่งไม่ถึง (FortiGate/DNS) | `::error::` + exit 1 — ฝั่ง Healthchecks.io จะเห็นเป็น "เงียบ" แล้วแจ้งเตือนเอง |

ก่อนเปิดใช้: (1) ✅ 2026-10-04 — `curl -v https://hc-ping.com/` จาก `mob04` ผ่าน FortiGate (TLS verify ผ่าน, issuer
Sectigo ไม่ใช่ใบของ FortiGate; ถ้าวันหนึ่งกลับมาเป็น `x509`/SSL error ให้สงสัยตรงนี้ก่อน — เคยบล็อก `ghcr.io` จนถึง 2026-09-29) (2) ทีมสมัคร Healthchecks.io สร้าง check period 5 นาที + grace ตามต้องการ ตั้งช่องทางแจ้งเตือน
(3) เพิ่ม `HEALTHCHECKS_PING_URL=https://hc-ping.com/<uuid>` ใน `DEMO_ENV_FILE` (`mob04-demo.env`) แล้วติดตั้งด้วยวิธีใดวิธีหนึ่งข้างล่าง — ต้องได้รับอนุมัติจากเจ้าของก่อน

- **`provision.yml`** (รันเป็น `cloud`) — 🔴 playbook นี้ **เขียนทับ `/opt/pos/.env` ทั้งไฟล์** จาก `DEMO_ENV_FILE` ดังนั้น
  `DEMO_ENV_FILE` ต้องมี **ทุกคีย์** ที่ VM ใช้อยู่ ไม่ใช่แค่คีย์ใหม่
- **ด้วยมือ** — (a) `sudo install -o deploy -g deploy -m 0755` สคริปต์จาก `origin/main` ลง `/opt/pos/scripts/`
  (b) `sudoedit /opt/pos/.env` เพิ่มคีย์ (c) `sudo crontab -u deploy -e` เพิ่มบรรทัด cron โดยมีบรรทัด
  `#Ansible: Srisurart POS Uptime Heartbeat` นำหน้า — `provision.yml` รอบหลังจะรับ entry นั้นไปดูแลแทนการเพิ่มซ้ำ

🔴 **อย่ากด *Ping now* ใน Healthchecks.io ก่อนที่ cron จะมีอยู่จริง** — check ถูก pause ไว้ ping แรกจะ resume มัน
ถ้า ping ด้วยมือก่อน cron มี check จะกลับมานับเวลาแล้วแจ้งเตือนเมื่อไม่มี ping ถัดไป

ตรวจบน VM: `sudo -u deploy /opt/pos/scripts/healthcheck-ping.sh; echo rc=$?` ได้ `rc=0` และ check เป็นสีเขียว ·
`HEALTHCHECK_READY_URL=https://127.0.0.1/health/nope` ทำให้แดง + แจ้งเตือน แล้ว cron รอบถัดไปกลับเป็นเขียว ·
log ดูที่ `sudo journalctl -t pos-healthcheck` · probe ลองซ้ำ 3 × 15 วิก่อนรายงาน — กรณีแย่สุด ~2 นาที
(probe ≈85 วิ + ping ≈47 วิ) ยังอยู่ในรอบ cron 5 นาที

---

## 8. etcd — dynamic config (ไม่ใช่ข้อมูล ไม่ใช่ความลับ)

สถานะ 2026-09-14: **ทั้งสองฝั่งอยู่บน `main` แล้ว** — service (#64) และ `RuntimeConfigService` (#66,
merge มาก่อนตามแผนใน PR #109) มาบรรจบกันที่ `x-app-env` ใน `docker-compose.yml`

* service `etcd` บน compose network เท่านั้น (ไม่มี `ports:`), auth เปิดผ่าน job แยก `etcd-init`
  (ดูข้อถัดไป) ด้วย root password จาก `.env` ตัวแปร `ETCD_ROOT_PASSWORD` — ตัวเดียวกับที่
  `x-app-env` ส่งให้ api/worker ทุกตัวใช้ authenticate, `mem_limit 256m`
* image: `gcr.io/etcd-development/etcd:v3.6.12` — image ทางการของโปรเจกต์ etcd เอง ปักหมุด tag
  แบบเดียวกับ image อื่นในไฟล์นี้ ทำให้ CVE แก้ด้วยการ**บั๊มป์ tag**ได้ (กติกาเดิม "bump, never
  suppress") แทนที่จะเป็น image เวนเดอร์ที่ frozen ไม่มีอะไรให้บั๊มป์ · **ยังเสิร์ฟ gRPC-gateway HTTP
  API อยู่** (`/v3/kv/range`, `/v3/watch`) — ตรวจด้วย `curl` ตรง ๆ กับ tag นี้แล้ว ไม่ได้เดาจาก
  changelog (ฉบับก่อนของเอกสารนี้เข้าใจผิดว่า etcd 3.6+ ตัด gRPC-gateway ทิ้งทั้งสาย ซึ่งไม่จริง —
  v3.6.12 ยังเสิร์ฟให้)
* image ทางการไม่มี shell (มีแค่ไบนารี `etcd`/`etcdctl`/`etcdutl`) และ etcd ก็ไม่มี hook แบบ
  `docker-entrypoint-initdb.d` ที่ `docker/postgres/init/` ใช้ — การสร้าง root user + เปิด RBAC
  จึงเป็น job แยก `etcd-init` (image `curlimages/curl`, รูปแบบเดียวกับ `certgen`) ที่ยิง HTTP API
  ตรง (`/v3/auth/user/add`, `/v3/auth/role/add`, `/v3/auth/user/grant`, `/v3/auth/enable`) แล้ว
  **assert ผลจริง** (root authenticate ได้, อ่านแบบไม่ auth ถูกปฏิเสธ) ไม่ใช่เชื่อว่าคำสั่ง bootstrap
  ผ่านเฉย ๆ · idempotent — รันซ้ำกับ volume ที่ bootstrap แล้วจะ short-circuit ที่ authenticate ครั้งแรก
* ฝั่ง NestJS: `RuntimeConfigService` อ่านตอน boot แล้ว **watch** ผ่าน gRPC-gateway HTTP ของ etcd v3
  (`/v3/kv/range`, `/v3/watch`) ด้วย `fetch` — ไม่ใช้แพ็กเกจ `etcd3` (CJS + grpc-js บน build ESM)
* **watch ต่อจาก revision เสมอ (#120, PR #129):** เก็บ `header.revision` จาก range และ `mod_revision`
  ของทุก event แล้วเปิด watch ที่ `+1` · boot แล้วต่อ etcd ไม่ได้ → ยัง retry ต่อ (อ่าน key ใหม่ก่อน watch) ·
  compact → อ่านใหม่ · ทุกการต่อใหม่ (รวม stream ที่ปิดเองแบบปกติ) ผ่าน backoff 1–30 s ที่ reset เมื่อได้
  event จริงเท่านั้น · "เตือนครั้งเดียว" = warn ครั้งแรกของแต่ละช่วงที่ etcd ล่ม ที่เหลือเป็น debug
* **ไม่มี etcd แอปต้อง boot ได้** — log เตือนครั้งเดียว ใช้ค่าจาก env · การเช็ค `required()` ของ env เดิม
  ไม่เปลี่ยน (smoke ใน `server.yml` พึ่งพฤติกรรมนั้น) · ไม่มี `depends_on` จาก `api-*`/`worker` ไปยัง
  `etcd`/`etcd-init` และ `/health/ready` **ไม่** เช็ค etcd ด้วยเหตุผลเดียวกัน (`server/README.md`
  *Invariants*)
* 🔴 **root password ถูกใช้ตอน bootstrap ครั้งแรกเท่านั้น** — เปลี่ยน `ETCD_ROOT_PASSWORD` ใน `.env`
  ทีหลัง**ไม่**ทำให้รหัสผ่านจริงใน etcd เปลี่ยนตาม (ทดสอบจริงแล้ว): healthcheck ของ `etcd` เองจะเริ่ม
  fail auth ("invalid user ID or password"), และ `etcd-init` ที่รันซ้ำจะ fail ดัง ๆ (exit 1) — แต่ไม่มี
  อะไร depends_on `etcd-init` จึงเห็นได้แค่ใน `docker compose ps`/log ไม่ใช่ health ของ API · ฝั่ง
  `RuntimeConfigService` ก็ authenticate ไม่ได้เหมือนไม่มี etcd เลย คือ fail-open เงียบ ๆ ด้วย log
  เตือนครั้งเดียว แล้ว retry ด้วย backoff (#120) ที่ fail ต่อไปจนกว่ารหัสผ่านจะตรง · จะหมุนรหัสผ่านจริงต้อง `etcdctl user passwd root` กับ store ที่รันอยู่
  (ยังไม่มี ticket) หรือรีเซ็ต volume `etcd-data` ให้ `etcd-init` bootstrap ใหม่ — ดูรายละเอียดใน
  `server/README.md` *Dynamic config*
* key แรกและตัวเดียวในรอบนี้: **`/pos/config/log_level`** (`info`/`debug`) — service ต้องเรียก
  `logger.level = …` ให้เห็นผลใน log ทันที (สาธิตได้: `etcdctl put` แล้วดู log เปลี่ยน — คำสั่งจริงอยู่ใน
  `server/README.md` *Dynamic config (etcd, #64/#66)*)
* **ไม่ทำ:** maintenance mode (ต้องมีข้อความไทยหน้าเคาน์เตอร์ใหม่ — `CLAUDE.md` ห้ามแต่งเอง),
  ค่า rate limit (ไม่มีผู้ใช้ — ADR-0006 เก็บโควตาใน `tenants.plan`), อะไรก็ตามที่เป็นข้อมูลธุรกิจ ·
  seed key แรกตอน deploy ยังเป็นของ `cd.2` (#67) ไม่ใช่ของรอบนี้ — #64 ส่งมอบ store เปล่าที่ทำงานได้
* **VM (`demo`):** `deploy/ansible/deploy.yml`'s "Ensure backing datastores, htpasswd-gen and etcd
  are running" step (certgen ย้ายไปเป็น task `run --rm` ของตัวเอง 2026-10-03) now also brings up `etcd` — ทุก step หลังจากนั้นใน playbook ใช้
  `--no-deps` ดังนั้น service ที่ไม่อยู่ใน `up -d` บรรทัดนี้จะไม่มีวันถูกสร้างขึ้นเลยบน VM · `etcd-init` ไม่อยู่ใน
  `up -d` แล้ว: playbook copy สคริปต์ไป `/opt/pos/docker/etcd/` แล้วรัน `run --rm etcd-init` แบบรอผล (fail = deploy
  fail) และ assert ว่า etcd ปฏิเสธ request ที่ไม่มี credential — ก่อน fix นี้ auth ไม่เคยเปิดบน VM (§7 runbook) · **ก่อน deploy
  ครั้งถัดไป (merge แล้ว) ต้องเพิ่ม `ETCD_ROOT_PASSWORD` ลงใน secret `DEMO_ENV_FILE`** (§5) ไม่งั้นทุกคำสั่ง `docker compose`
  บน VM จะ fail ตั้งแต่ interpolation (`required variable ETCD_ROOT_PASSWORD is missing a value`)
  · 🔴 **แก้ 2026-09-23:** ทั้งหมดในข้อนี้คือสิ่งที่ playbook *จะ*ทำ — ยังไม่เคยรันบน `mob04` (ไม่มี deploy ไหนถึง VM) ·
  auth ของ etcd บน VM ยังปิดอยู่ (#365 เปิด — §7 runbook แถว etcd)

---

## 9. Nginx เมื่อเสิร์ฟทั้ง web และ API (origin เดียว ไม่ต้อง CORS ตอน `q1`)

บล็อก `location` ที่ต้องมี (เรียงจากเฉพาะเจาะจงไปทั่วไปเพื่อให้อ่านง่าย — ตัวตัดสินจริงคือ **longest-prefix match** ของ Nginx ไม่ใช่ลำดับในไฟล์ ลำดับจะมีผลก็ต่อเมื่อมี regex location):

1. `/health/` → upstream api
2. `/api/v1/platform/` → upstream api **พร้อม allow/deny list เดิม** — 🔴 บล็อก `/platform/` ที่มีอยู่
   ตอนนี้**ไม่มีทางถูกเรียกถึง** เพราะ `setGlobalPrefix('api/v1')` วาง admin plane ไว้ที่
   `/api/v1/platform/*` (บั๊กเดิม พบตอน scrutinize) · #44 ต้องมี test ว่า IP นอก allowlist ได้ 403 จาก Nginx
3. `/api/` → upstream api
4. `/` → `root /usr/share/nginx/html; try_files $uri $uri/ /index.html;`

และต้องเพิ่ม `include /etc/nginx/mime.types; default_type application/octet-stream;` ใน `http {}` —
conf ปัจจุบันไม่มี ทำให้ `.js`/`.wasm` ของ Flutter จะถูกส่งเป็น `text/plain` และแอปไม่ boot

> **แก้ 2026-09-23 (ตรวจกับ `server/docker/nginx/nginx.conf`):** สองจุด 🔴 ข้างบนแก้แล้ว — `include /etc/nginx/mime.types`
> อยู่ที่บรรทัด 7 และ `location /api/v1/platform/` พร้อม allow loopback + `deny all` อยู่ที่บรรทัด 87 (#270, PR #308) ·
> IP แอดมินจากนอกเครื่องยังเป็น `TODO(owner)` ในไฟล์ (Nginx ไม่อ่าน `PLATFORM_ADMIN_IPS` — ตัวแปรนั้นเป็นชั้นของแอป, #367) · ไฟล์จริงยังมี `location = /metrics` (404), `location = /sw.js` (no-cache) และ
> `location = /prometheus-remote-write/api/v1/write` (§10.3) นอกเหนือจากสี่บล็อกข้างบน

**รูปสินค้า และ import ไฟล์ใหญ่ (2026-10-10, PR #680):** `nginx.conf` มีสามบล็อกเพิ่มจากสี่ข้างบน —
(1) `location ^~ /img/` เสิร์ฟ `/img/<tenant UUID>/<32 hex>_{t,p}.webp` จาก volume `product-images` (mount `:ro` ที่ `/srv/product-images`; api และ worker เขียนที่ `/app/product-images`)
เฉพาะ `GET`/`HEAD` พร้อม `Cache-Control: public, max-age=31536000, immutable` + `X-Content-Type-Options: nosniff` — รูปแบบอื่นใต้ `/img/` และไฟล์ที่ไม่มี = `404` ธรรมดา (ไม่ตกไป `index.html`, ไม่มี header แคชยาว), ไม่มี `autoindex`, ไม่มี login (URL = UUID ร้าน + แฮช 128 บิต), ไม่มี `limit_req` · key เปลี่ยนเมื่อรูปเปลี่ยน ไฟล์จึงไม่เปลี่ยนเนื้อหา
(2) `location = /api/v1/backup/import` และ (3) regex `^/api/v1/platform/tenants/<uuid>/import$` ยก `client_max_body_size` เป็น `200m` + `proxy_request_buffering off` **เฉพาะสองที่นี้** (ที่อื่นยัง 10m; API ซ้ำเพดาน 200 MB สำหรับ owner ที่ตรวจ token แล้ว) ·
บล็อกที่ (3) ต้องซ้ำ allowlist ของ `/api/v1/platform/` บรรทัดต่อบรรทัด เพราะ regex ชนะ prefix · volume ถูกประกาศใน `server/docker-compose.yml` ไม่ใช่ `vm.override.yml` จึงไปถึง `mob04` กับ compose ที่ `deploy.yml` copy และ Nginx ถูก recreate ทุก deploy (§6; ลำดับ task ใน `docs/tutorial/VM-dploy-full-stack-tutorial.md` §6.1 ข้อ 4 และ 13) ·
CI: `nginx-check` รัน `deploy/scripts/test/nginx-img.test.sh` กับ nginx image จริง (ข้างหลัง `nginx -t`) · เฉพาะ `provision.yml`/การติดตั้งมือ ไม่ใช่ CD ที่อัปเดต `backup-db.sh` (§6) · ห้าม `down -v` — รูปไม่อยู่ใน `pg_dump`

**รูปหลักฐานตอนขาย (2026-10-12, [`10_SALE_PHOTO_EVIDENCE.md`](10_SALE_PHOTO_EVIDENCE.md) §5.3/§5.4):** volume ใหม่ **`sale-photos`** mount ที่ `/app/sale-photos` (`SALE_PHOTOS_DIR`) ใน api-1..3 + worker เท่านั้น ·
🔴 **Nginx ไม่ mount volume นี้** และไม่มี `location` ใดชี้ไป — รูปหลักฐานอ่านได้ทางเดียวคือ `GET /api/v1/sales/:saleId/photos/:photoId/{t|p}` ที่ต้อง login (`Cache-Control: no-store`) · ประกาศใน `server/docker-compose.yml` (ไม่ใช่ `vm.override.yml`) จึงไปถึง `mob04` เอง · `server/Dockerfile` สร้าง `/app/sale-photos` เป็นของ `node` ·
`backup-db.sh` เก็บ volume นี้เพิ่มเป็น `pos_sale_photos_<ts>.tar.gz` (+ `.sha256`) อ่านผ่าน `docker compose exec -T worker tar` (Nginx ไม่ mount) — กฎ `.partial`/prune/offsite เดียวกับ dump · ไม่มี volume = `::warning::` แล้ว exit 0, เก็บพลาด = `::error::` + exit 1 ·
🔴 **CD ไม่อัปเดต `/opt/pos/scripts` — ต้องติดตั้ง `backup-db.sh` ตัวใหม่บน `mob04` เอง** (`sudo install -o deploy -g deploy -m 0755` แล้วเทียบ sha256 กับ `origin/main`, หรือรัน `provision.yml`) ไม่งั้น backup คืนนั้นไม่มีรูปหลักฐาน · `restore-db.sh` ไม่กู้ไฟล์รูป (เหมือนรูปสินค้า) · import (owner/platform) ไม่แตะทั้งแถว `sale_photos` และ volume นี้ · ห้าม `down -v`

**Cache ของ web (2026-09-28):** `location /` ส่ง `Cache-Control: no-cache` ทุกไฟล์ (browser ต้อง revalidate —
ไม่เปลี่ยนได้ 304 ถูก ๆ) เพราะชื่อไฟล์ Flutter ไม่เปลี่ยนข้าม release · ข้อยกเว้นเดียวคือ regex location
`^/main\.[0-9a-z]+\.dart\.js$` → `public, max-age=31536000, immutable` และ `try_files $uri =404` (ห้าม fallback เป็น
`index.html` — main ที่หายต้องเป็น 404 ไม่ใช่ HTML ที่ไป parse เป็น JS) · `sw.js` มี `CACHE_NAME = srisurart-pos-<sha12>`
ต่อ release (byte เปลี่ยน → browser ติดตั้ง SW ตัวใหม่ แล้วขึ้นแถบ "มีเวอร์ชันใหม่") — ของเดิม `srisurart-pos-v1` คงที่
ทำให้ SW แบบ cache-first เสิร์ฟ release เก่าตลอดไป

🔴 **Nginx ต้องเป็น proxy ตัวเดียวหน้า API (#134):** `configureApp` ตั้ง `trust proxy` = 1 ให้ `req.ip` คือ
ค่าขวาสุดของ `X-Forwarded-For` ที่ Nginx ต่อท้ายจาก `$remote_addr` — rate limit ของ login (`auth:ip:*`) และ IP ใน
`audit_log` พึ่งค่านี้ · ถ้าวาง proxy อีกตัวหน้า Nginx (CDN, TLS terminator ของคณะ) ค่านั้นจะกลายเป็น IP ของ proxy
ทุก client ใช้ bucket เดียวกันอีก = บั๊ก #134 กลับมา → ต้องเพิ่มจำนวน hop หรือใช้ `real_ip` ของ Nginx ก่อนเปิดใช้

~~หน้า web บน VM คือ **build Drift ตัวปัจจุบัน** — POS เดี่ยวที่คุยกับใครไม่ได้ ใช้สาธิต pipeline
เท่านั้น ไม่มีข้อมูลร้าน · จะเปลี่ยนเมื่อ `q1` ต่อ `ApiRepository` เสร็จ (#52)~~ — **แก้ 2026-09-23:** ตั้งแต่ #342 image web
build ด้วย `--dart-define=USE_API_WRITES=true --dart-define=API_BASE_URL=` (`flutter.yml` ขั้น *flutter build web*) คือ
**โหมด server** ที่เขียนผ่าน API origin เดียวกับ Nginx · ยังไม่มีข้อมูลร้าน (demo tenant) · ~~และยังไม่เคย deploy ถึง VM~~ (**แก้ 2026-09-30:** deploy ถึง `mob04` แล้ว `e50f4fa`)

---

## 10. Monitoring: Node Exporter + Prometheus + Grafana (#63 `ops.1` — shipped as a compose overlay)

สแต็ก Monitoring กำหนดบทบาทชัดเจนคือ **Node Exporter (Host Metrics) + Prometheus (Metric Collector & TSDB) + Grafana (Dashboard)** เพื่อควบคุมการใช้งานทรัพยากรให้อยู่ในงบ RAM:

| ส่วนประกอบ | บทบาทหน้าที่ | เครื่องมือ | แหล่งข้อมูล / กลไก |
|---|---|---|---|
| **Host Metrics** | วัด CPU, RAM, Disk I/O, Network ของ VM | **Node Exporter** | Scrape host `/proc`, `/sys`, `/rootfs` (พอร์ต 9100 เข้าถึงเฉพาะใน compose network) |
| **Metrics Collector** | Scrape time-series metrics และเก็บใน TSDB | **Prometheus** | Scrape Node Exporter และ NestJS application metrics (`/metrics` เช่น RPS, latency p95, error rate) |
| **Unified Visualization** | แดชบอร์ดแสดงผลรวมศูนย์หน้าเดียว ปลอดภัยผ่าน SSH Loopback | **Grafana** | แสดงแดชบอร์ด host resources + business SLIs (พอร์ต 3000 ผูก 127.0.0.1) |

`docker compose -f server/docker-compose.yml -f deploy/compose/monitoring.yml up -d` (บน VM
เพิ่ม `-f deploy/compose/vm.override.yml` — ลำดับ `-f` ต้องขึ้นต้นด้วย `docker-compose.yml`
เสมอ เพราะ path สัมพัทธ์ในทุกไฟล์ที่ compose เอามารวมกันอิงกับ *project directory* = โฟลเดอร์ของ
ไฟล์ `-f` ตัวแรก คือ `server/` ไม่ใช่โฟลเดอร์ของไฟล์ override เอง):

* `deploy/compose/monitoring.yml`: `node-exporter` (host metrics, ไม่มี `ports:` เลย — ถูก scrape
  ผ่าน compose network เท่านั้น), `prometheus` (config ที่ `deploy/prometheus/prometheus.yml`,
  ผูก `127.0.0.1:9090`), `grafana` (provisioning จาก `deploy/grafana/` — datasource + dashboard
  JSON 1 อัน ที่ `deploy/grafana/dashboards/pos-overview.json`, ผูก `127.0.0.1:3000`) — ทั้งสามมี
  `mem_limit` (64m / 512m / 256m ตาม §5) และ `healthcheck` แบบเดียวกับ service อื่นในสแต็ก
* Prometheus scrape job: `node` (node-exporter, ให้ 3 panel แรกของ dashboard) — job `api-readiness`
  (`/health/ready` ที่ตอบ JSON, `up` เป็น 0 เสมอ) ถูกลบ 2026-10-21 เพราะ Prometheus 3 ปฏิเสธ content-type นั้น
  และไม่มี rule/panel ใดใช้ (readiness ดูจาก Gatus แทน) — job `api-metrics` (`/metrics`, unprefixed ตาม
  `02_API_SCREENS.md` แถว `GET /metrics | internal`) เปิดใช้งานใน #339/#340
  🔴 **พบระหว่างสร้างไฟล์นี้ (วัดจริงกับ Prometheus container):** `up` ของ Prometheus วัดจากว่า
  parse body เป็น Prometheus text-exposition format ได้ไหม ไม่ใช่แค่ HTTP 200 — `/health/ready`
  ตอบ JSON ซึ่ง parse ไม่ผ่าน ทำให้ target ทั้งสามขึ้น **DOWN ใน Prometheus UI ตลอดเวลา แม้ API จะ
  รันอยู่จริง** จนกว่า job `api-metrics` จะเปิดใช้งาน — เป็นข้อจำกัดที่รับทราบแล้ว ไม่ใช่บั๊กของ
  overlay นี้ (ตั้งใจไม่เพิ่ม `blackbox_exporter` หรือ exporter อื่นเพื่อแก้ ตามสโคปของ #63)
* dashboard เดียว (provisioned): CPU / RAM / disk ของ VM (query จาก node-exporter,
  มีค่าจริงทันทีที่ stack รัน) + **SLI จาก `02_API_SCREENS §9`**: success rate และ p95 —
  สอง panel นี้มีข้อมูลจริงแล้วตั้งแต่ #339/#340 (ชื่อ metric ที่ผูกไว้ตามธรรมเนียม prom-client —
  `http_requests_total` / `http_request_duration_seconds_bucket` — ยืนยันตรงกับที่ API ส่งออกแล้ว)
  🔴 middleware **ไม่นับ** `/metrics` และ `/health/live` `/health/ready` เพราะ scrape ของ Prometheus
  (15 วิ × 3 instance) กับ healthcheck ของ compose (15 วิ × 3) เป็น 200 ที่การันตี ถ้านับรวม
  จะกลบอัตราพลาดของคำขอจริงบน panel ทั้งสอง (`server/src/metrics/metrics.middleware.ts`)
  + panel error rate แยก status code และ panel `pos_idempotency_replay_total` เพิ่มใน #341
  + **2026-10-04: +17 panel (12 → 29)** — ใช้แค่ Prometheus + API ที่มีบน VM อยู่แล้ว ไม่ต้องเพิ่ม service:
  - กลุ่ม API (id 13–19): `up{job="api-metrics"}` ต่อ instance, request rate รวม/ต่อ route, p95 ต่อ route,
    5xx ต่อ route, RSS และ event-loop lag p99 ต่อ instance (`process_*`/`nodejs_*` จาก prom-client)
  - กลุ่มงานร้าน/ภายใน (id 20–26): `pos_documents_total` (บิล/ยกเลิก/คืน — ยอดรวมและต่อนาที),
    `pos_db_pool_connections` in use เทียบ `pos_db_pool_max_connections` และ waiting (#162: pool เต็ม + มีคนรอ
    = ใกล้ deadlock), login refusals (`/auth/token` 4xx), `pos_queue_jobs` ที่รอ/กำลังทำ/เลื่อน และที่ล้ม
    (`max() by (queue,…)` — ทั้ง 3 instance อ่านคิวเดียวกันใน Redis)
  - read vs write (id 27–29): rate, p95, success แยกตาม method — read = `GET|HEAD`, write = ที่เหลือยกเว้น
    `OPTIONS` · ค่ารวมของ id 4/5 กลบกรณีขายพังแต่ดูข้อมูลได้
  - k6 (id 6–10) ย้ายลงล่างสุด · `NaN` ใน panel rate/p95 = ไม่มี request ในช่วงนั้น ไม่ใช่เสีย
* ไม่มี Alertmanager (alert ใช้ Grafana alerting ในตัว + Gatus → Discord ตั้งแต่ 2026-10-13, §10.5) · ทุกอย่างผูก `127.0.0.1` เข้าผ่าน SSH tunnel (§7) · Grafana admin password
  ต้องมาจาก `GRAFANA_ADMIN_PASSWORD` ใน `.env` (`.env.example` มีตัวอย่าง) — stack fail fast ถ้าไม่ตั้ง
  เหมือน secret ของ datastore ตัวอื่น
* `deploy/scripts/validate.sh` เช็ค overlay นี้ด้วย (`docker compose config` ของ base + vm.override
  + monitoring, และ `promtool check config` ของ `prometheus.yml`)
* **ต่อเข้า Ansible แล้ว (#121):** `deploy/ansible/deploy.yml` ใส่ `-f monitoring.yml` เฉพาะคำสั่ง
  compose ของ monitoring (คำสั่งของ POS ไม่โหลดไฟล์นี้ — §6 ข้อ 9), copy `monitoring.yml` ไป `/opt/pos/` และ copy `deploy/prometheus/` + `deploy/grafana/`
  ไป `/opt/pos/deploy/` (ไฟล์ที่ถูกลบ/rename ใน repo ถูกลบบน VM ด้วย — เทียบ path แบบ `relpath` สองฝั่ง
  ห้าม `realpath` ฝั่งเดียว ไม่งั้นรันผ่าน path ที่มี symlink จะลบ config ทั้งหมด), `up -d` ทั้งสาม service
  **หลัง** `/health/ready` ผ่านและบันทึก SHA แล้ว · `--force-recreate prometheus grafana` **ทุกครั้ง**ที่ block
  นี้รัน (bind mount ไฟล์เดี่ยวยึด inode เก่าหลัง copy และ config hash ของ compose ไม่เปลี่ยน) — #148: เดิม
  recreate เฉพาะเมื่อ copy รอบนั้นเปลี่ยนไฟล์ ถ้ารอบนั้น copy แล้วไปพังทีหลังใน block release ถัดไป copy ไม่เปลี่ยน
  อะไร Prometheus จึงค้าง config เก่าไปตลอด · checksum ของไฟล์ที่ mount ก็แทนไม่ได้ เพราะ provisioning ของ
  Grafana เป็น mount แบบโฟลเดอร์ ที่เห็นไฟล์ใหม่ทันทีแต่ Grafana ยังใช้ของที่อ่านตอน start · block รันเฉพาะ
  `image_tag` ใหม่ ต้นทุนคือ monitoring หายไปไม่กี่วินาทีต่อ release (TSDB/Grafana state อยู่ใน named volume) · probe
  `127.0.0.1:9090/-/healthy` + `127.0.0.1:3000/api/health` ไม่ผ่าน = **WARNING ไม่ fail** (§6 ข้อ 9) ·
  ปิดได้ด้วย `-e enable_monitoring=false` (หรือ `ENABLE_MONITORING=false`) ซึ่ง `rm -sf` container
  monitoring ที่ค้างจาก deploy ก่อน (`rm` พังไม่ทำให้ deploy fail แต่พิมพ์ WARNING — #148) · สลับ flag บน VM ที่รัน SHA นั้นอยู่แล้วไม่มีผลจน release ถัดไป
  (§6 ข้อ 1 จบ play ก่อน)
* 🔴 **ก่อน deploy ครั้งแรกหลัง #121 (merge แล้ว, PR #135):** เพิ่ม `GRAFANA_ADMIN_PASSWORD` ใน secret `DEMO_ENV_FILE`
  แล้วรัน `provision.yml` ใหม่ (`.env` บน VM มาจาก secret นี้ทางเดียว) ไม่งั้น monitoring ขึ้นไม่ได้
  (WARNING, release ของ POS ยังผ่าน) — คู่กับ `ETCD_ROOT_PASSWORD` ของ PR #113 ซึ่ง**ยัง**ทำให้ deploy fail
  ถ้าไม่มี เพราะอยู่ใน `docker-compose.yml` ฐาน
* 🔴 **path ของ bind mount คือ `${MONITORING_CONFIG_DIR:-../deploy}/…`** — path สัมพัทธ์ resolve กับ
  project directory ซึ่งจาก repo คือ `server/` แต่บน VM คือ `/opt/pos/` แบนราบ (`../deploy/…` จะเป็น
  `/opt/deploy/…` และ Docker สร้างโฟลเดอร์ว่างให้เงียบ ๆ) — playbook ตั้ง `MONITORING_CONFIG_DIR=./deploy`
  ให้ ถ้ารัน compose **ด้วยมือบน VM** ต้องตั้งตัวแปรนี้เองด้วย

### 10.2 การประเมินและปฏิเสธ Wazuh / SIEM หนัก (Architectural Evaluation on Memory Footprint)

ในการออกแบบเบื้องต้น มีการพิจารณาการใช้ Wazuh สำหรับ Security Monitoring และ Log Ingestion แต่จากการประเมิน (Scrutinize) เชิงลึก พบว่า:
1. **กิน RAM สูงเกินงบ (Excessive Footprint):** Wazuh Server ประกอบด้วย Wazuh Manager, Indexer (OpenSearch), และ Dashboard ซึ่งต้องการ RAM รวมอย่างน้อย 4–5 GB (เฉพาะ JVM Heap ของ OpenSearch ต้องการ 2–4 GB)
2. **ความเสี่ยงต่อระบบหลัก (OOM Risk):** VM คณะ (`demo`) มี RAM เพียง 6 GB และระบบ POS ทั้งหมด (Postgres, Redis ×2, API ×3, Worker, Bull-Board, etcd) ใช้ RAM ไปแล้ว ~3.4 GB หากรัน Wazuh ร่วมด้วยจะทำให้ RAM เกิน 6 GB ทันที ส่งผลให้ Linux OOM Killer ยิง Database หรือ API Container ดับ
3. **ข้อสรุปทางสถาปัตยกรรม:** จึงปฏิเสธการติดตั้ง Wazuh และเลือกใช้ **Node Exporter + Prometheus + Grafana** ซึ่งกิน RAM รวมเพียง ~832 MB อยู่ในงบรวม ~4.2 GB / 6 GB อย่างปลอดภัย ส่วนความปลอดภัยด้านช่องโหว่ (CVE) มอบหมายให้ Trivy สแกนใน CI Pipeline ล่วงหน้าแทน

### 10.3 k6 remote-write receiver (#251 — distributed load-test evidence)

`server/test/k6/README.md` เป็น runbook เต็ม; ที่นี่คือสิ่งที่ต่อเข้า Ansible/compose จริง

* **เส้นทาง:** Prometheus ใน `deploy/compose/monitoring.yml` เปิด `--web.enable-remote-write-receiver` ได้เมื่อ `.env` สั่ง
  (endpoint จริงของ Prometheus คือ `POST /api/v1/write`) แต่ **ไม่ publish port ใหม่ใด ๆ** — เข้าถึงได้
  ทางเดียวคือผ่าน `location = /prometheus-remote-write/api/v1/write` ใน
  `server/docker/nginx/nginx.conf` ซึ่งเป็น **exact match บน path เดียว ไม่ใช่ prefix** (proxy แค่
  `/api/v1/write` เส้นเดียว — path อื่นใต้ prefix เดียวกัน เช่น `/api/v1/query` ตอบ `404` เสมอจาก
  location อีกอันที่จับ prefix นี้ไว้ทั้งหมด) ป้องกันไม่ให้ query/series/status/config/federate/metrics
  API ทั้งชุดของ Prometheus หลุดออกไปให้ใครก็ได้ที่มี credential เดียวกัน — การอ่านผล (query) ทำผ่าน
  Grafana เท่านั้น (SSH tunnel ตามปกติ, §7)
* **การเข้าถึง:** ต้องผ่านทั้งสองชั้น (Nginx's default `satisfy all`) — IP allowlist (RFC1918 +
  campus CIDR ที่ owner ต้องเติมเอง ดู `TODO(owner)` ใน `nginx.conf`) **และ** HTTP Basic Auth
  * credential มาจาก `K6_REMOTE_WRITE_BASIC_AUTH_USER`/`_PASSWORD` ใน `server/.env`
    (`.env.example` มีค่า dev-only เท่านั้น — **ห้าม commit ค่าจริง**) — บน VM ต้องเพิ่มสอง key นี้
    ใน secret `DEMO_ENV_FILE` แล้วรัน `provision.yml` ใหม่ ก่อนการยิง k6 จริงครั้งแรก เหมือนที่
    `ETCD_ROOT_PASSWORD`/`GRAFANA_ADMIN_PASSWORD` ต้องทำมาก่อนหน้านี้
  * htpasswd ไฟล์ถูกสร้างโดย `htpasswd-gen` (`server/docker-compose.yml`) — one-shot container
    รูปแบบเดียวกับ `certgen` ของ cert TLS, idempotent, ต้องรัน**ก่อน** Nginx ทุกครั้ง
    (`deploy/ansible/deploy.yml`: อยู่ใน task "Ensure backing datastores, htpasswd-gen
    and etcd are running" ซึ่งมาก่อน task "Validate the copied Nginx configuration"/
    "Recreate Nginx" เสมอ — ไม่งั้น `auth_basic_user_file` จะหาไฟล์ไม่เจอ)
* **receiver ปิดเป็นค่าเริ่มต้น (2026-12-29)** — เดิมเปิดค้าง และบน Pi พอร์ตของ Prometheus เข้าถึงได้จากทั้ง tailnet โดยไม่ต้อง
  login จึงเขียนค่าปลอมเข้าไปได้ (เช่น "backup ยังสด") · เปิดเฉพาะวันที่ยิง k6: ใส่
  `PROMETHEUS_REMOTE_WRITE_FLAG=--web.enable-remote-write-receiver` ใน `.env` แล้ว recreate `prometheus`
  (คำสั่งอยู่ใน `server/test/k6/README.md`) · เสร็จแล้วเอาบรรทัดออกและ recreate อีกครั้ง · ปิดอยู่ = push ได้ `404`
  เกตของ Nginx (allowlist + Basic Auth) ยังเหมือนเดิม · ทดสอบทั้งสองสถานะใน `monitoring-alerting.test.sh`

---

### 10.4 Overlay สำหรับเครื่อง dev: log + infrastructure metrics (`observability.yml`, 2026-10-04)

**ใช้บนเครื่องผู้พัฒนาเท่านั้น — ไม่อยู่ใน deploy ของ VM** (`deploy.yml` ไม่โหลดไฟล์นี้) การเอาขึ้น `mob04` เป็น
owner decision: เพดาน RAM เพิ่ม ~1.1 GB (loki 512m + alloy 256m + postgres-exporter 64m + redis-exporter 64m +
cadvisor 256m) ขณะที่เพดานรวมของ stack บน VM ตอนนี้ 4,256 MB จาก RAM 5,920 MB **ไม่มี swap** (วัด 2026-10-04,
ใช้จริงรวม ~460 MB) — ควรวัดโหลด k6 (#380) ก่อน

| ส่วน | ไฟล์ | ทำอะไร |
|---|---|---|
| Loki | `deploy/loki/loki.yml` | เก็บ log 7 วัน (tsdb v13) · `127.0.0.1:3101` (3100 คือ Bull-Board) |
| Alloy | `deploy/alloy/config.alloy` | อ่าน log ทุก container ของ compose project นี้ผ่าน `docker.sock` → Loki · UI `127.0.0.1:12345` |
| exporters | `observability.yml` | postgres-exporter (superuser — **dev เท่านั้น**, VM ต้องใช้ role `pg_monitor`), redis_exporter (multi-target), cAdvisor |
| Grafana/Prometheus | `deploy/grafana-local/`, `deploy/prometheus-local/` | datasource Loki + dashboard *POS — infrastructure (local)* 15 panel + scrape job 3 ตัว |
| API จากโค้ดในเครื่อง | `deploy/compose/local-api.yml` | ทุก service ที่ใช้ image server (migrate, api-1..3, worker, bull-board) ใช้ image ที่ build เอง (ต้องอยู่หลัง `vm.override.yml`) |

* 🔴 ไฟล์ของ overlay นี้ **ห้ามวางใน `deploy/grafana/` หรือ `deploy/prometheus/`** — `deploy.yml` copy สองโฟลเดอร์นั้น
  ขึ้น VM ทั้งก้อน จะได้ datasource ที่ไม่มี Loki อยู่หลัง และ dashboard ที่ "No data" ทั้งหน้า
* Grafana ใต้ overlay ใช้ `volumes: !override` (Compose ≥ 2.24) mount provisioning ทีละไฟล์ เพราะ bind-mount ไฟล์ลงใน
  โฟลเดอร์ provisioning ที่ mount `:ro` ไม่ได้ → **เพิ่มไฟล์ใน `deploy/grafana/provisioning/` ต้องเพิ่มใน
  `observability.yml` ด้วย** ไม่งั้น Grafana ใต้ overlay จะไม่เห็น
* `prometheus.yml` มี `scrape_config_files: /etc/prometheus/scrape.d/*.yml` — บน VM ไม่มีโฟลเดอร์นี้เลย จึงไม่โหลดอะไรเพิ่ม · CI (`nginx-check`) รัน `promtool check config` ทั้งแบบ VM และแบบมี overlay
* 🔴 `docker.sock:ro` **ไม่จำกัด Docker API** — Alloy และ cAdvisor สั่ง start/stop container ได้ · cAdvisor ยังรัน `privileged: true` และ mount `/` ทั้งเครื่อง — ใช้บนเครื่อง dev เท่านั้น
* วิธีค้น log: [`deploy/loki/README.md`](../../deploy/loki/README.md)

### 10.5 Alerting → Discord + Gatus uptime (2026-10-13 — ADR-0013 addendum 2026-10-13 **Accepted** โดย owner 2026-10-18)

> 🔴 **สถานะ 2026-10-17: release แล้ว** — PR #727 (`develop` → `main`, merge commit) = `main` `21ad935` · Deploy (demo) run
> `39042973596` approve แล้ว Ansible `failed=0`, `/health/ready` ok, `/opt/pos/.current_sha` = `21ad935…` (ตรวจทาง SSH) · **ไม่ได้รัน
> `provision.yml`** — ทำมือทาง SSH (user `cloud`): ติดตั้ง `backup-db.sh` ของ release (sha256 `c312728f…`, ตัวเก่า
> `.backup-db.sh.prev-5c7f210`), สร้าง `/opt/pos/node-textfile` (deploy:deploy 0755), รัน `backup-db.sh` หนึ่งครั้งในสภาพ cron (rc=0) →
> gauge `pos_backup_last_success_timestamp_seconds` ขึ้นใน Prometheus · Grafana 10 rule = Normal · Gatus 9/9 endpoint success ·
> ✅ **Discord ใช้งานแล้ว 2026-10-18:** ตั้ง `ALERT_DISCORD_WEBHOOK` ใน `/opt/pos/.env` ด้วยมือ (สำรอง `.env.bak-20261018T041536Z`; egress ไป Discord ตรวจ 2026-10-17:
> HTTP 200, ผู้ออกใบรับรอง Google Trust Services ไม่ใช่ FortiGate) แล้ว recreate `grafana` + `gatus` · ทดสอบ contact point ของ Grafana → `discord ok` · heartbeat Healthchecks.io (§7b) **ลบออกจาก `mob04` แล้ว 2026-10-18**
> (owner ของบัญชี pause check ก่อน; ลบด้วยมือผ่าน SSH: cron, `healthcheck-ping.sh`, `HEALTHCHECKS_PING_URL` — สำรองไว้ที่ `/opt/pos/.env.bak-20261018T024347Z`,
> `/opt/pos/.deploy.cron.bak-20261018T024347Z`, `/opt/pos/scripts/.healthcheck-ping.sh.removed-20261018T024347Z`) · pre-migrate dump ยังไม่เคยรันจริง ·
> เจ้าของตัดสินแล้ว 2026-10-18: เก็บ pre-migrate 30 วัน (PDPA) และรับรอง ADR-0013 addendum ทั้ง 2 ฉบับ · บันทึก: `docs/handoff_log/session-2026-10-17-release-727.md`

แทน heartbeat Healthchecks.io (§7b — ปลดแล้ว: บัญชีนั้นไม่ใช่ของทีม) ด้วยของที่รันบนเครื่องเองทั้งหมด ส่งเตือนเข้า
**Discord webhook ตัวเดียว** (`ALERT_DISCORD_WEBHOOK`) — ไม่มี Alertmanager (ยังอยู่ในรายการ "ตั้งใจไม่ทำ" §1)

| ส่วน | ที่อยู่ | ทำอะไร |
|---|---|---|
| **Grafana alerting** (built-in) | `deploy/grafana/provisioning/alerting/pos-alerts.yml` | contact point `discord` + policy (ไม่มี policy = contact point ไม่ถูกใช้) + 20 rule (เพิ่ม 2 ตัว 2026-12-29: ยอดในสมุดเปลี่ยน / งานเทียบสมุดไม่ได้รัน — `docs/rules/metrics-monitoring.md`) (datasource uid `Prometheus`): api instance down (`up{job="api-metrics"}` 5m — job `api-readiness` ที่ `up` = 0 ตลอดถูกลบแล้ว 2026-10-21), node-exporter down 5m, Gatus down 5m, 5xx > 5% 5m, p95 > 1s 10m (ทั้งสองเฉพาะเมื่อ traffic > 0.05 req/s และ**ไม่นับ** `POST /ai/product-suggestions` ทุกส่วนของสูตร — panel id 4/5/28/29 เช่นกัน), route AI ตอบ 5xx ที่ไม่ใช่ 503/504 ใน 15m (2026-12-26), `pos_db_pool_connections{state="waiting"}` > 0 2m, api restart > 1 ครั้งใน 15m, disk `/` หรือ `/srv/pos-data` (Pi 5) > 85% 10m, MemAvailable < 10% 10m, **backup stale** (`time() - max(pos_backup_last_success_timestamp_seconds)` > 26h, no data = **Alerting**) · `for:` ≥ 5m กับทุกอย่างที่ rolling deploy ทำให้สะดุดได้ |
| **Gatus** `v5.37.0` (pin digest, amd64 + arm64) | service `gatus` ใน `deploy/compose/monitoring.yml` · config `deploy/gatus/config.yaml` | ทุก 1 นาที, fail 3 ครั้งติด → Discord, หายแล้วแจ้ง resolved: `${POS_URL}/health/ready` 200 **ผ่าน Nginx + TLS** และใบ cert เหลือ > 14 วัน (`[CERTIFICATE_EXPIRATION] > 336h`), platform-ui **403** (= ขึ้นอยู่: nginx ของมัน `allow 172.30.0.1` เท่านั้น ทุก container ได้ 403 — `server/docker/platform-ui/nginx.conf`), bull-board 401 (= ยังมีรหัส), TCP postgres/redis-cache/redis-queue/etcd, grafana `/api/health`, prometheus `/-/ready` · `metrics: true` → Prometheus job `gatus` · storage = memory (recreate แล้วประวัติหาย ไม่เป็นไร) |
| **จำนวนแถวใน dump** (2026-12-29) | `backup-db.sh` → `pos_backup_rows.prom` | นับจากไฟล์ dump เอง (`tenants`/`products`/`sales`) ทุกรอบตามตาราง · 0 ร้าน หรือหายเกิน 10% จาก 7 วัน = แจ้ง · dump ที่ไม่มีร้าน = ไม่ลบ backup เก่าทั้งในเครื่องและนอกเครื่อง |
| **ดิสก์ข้อมูล** (2026-12-29) | `disk-health.sh` (root, ทุกชั่วโมง, ติดตั้งโดย `provision.yml` เฉพาะเครื่องที่มี `/srv/pos-data`) → `pos_disk.prom` | SMART + อุณหภูมิ · กฎคู่กัน: read-only, ไม่มี flush, ร้อน · 🔴 ดิสก์ที่ตายทำให้ Grafana (อยู่บนดิสก์เดียวกัน) เงียบได้ — PC watchdog คือตัวที่ยังแจ้งได้ |
| **backup freshness gauge** | `deploy/scripts/backup-db.sh` (ท้ายสคริปต์) → `/opt/pos/node-textfile/pos_backup.prom` → node-exporter `--collector.textfile.directory` | เขียน (tmp + `mv`, 0644) **เฉพาะ run ที่ exit 0 และไม่ใช่ DB-only** (`BACKUP_VOLUMES=0` = dump ก่อน migrate ไม่นับ; ไม่ตั้ง = 1) · โฟลเดอร์ไม่มี = `::warning::` backup ยังผ่าน · run กลางคืน (ไม่ใช่ `BACKUP_VOLUMES=0`) ลบ dump ใน `/opt/pos/backups-pre-migrate` ที่เกิน 30 วันด้วย (`BACKUP_PRE_MIGRATE_KEEP_DAYS`, ชั้นบนสุดเท่านั้น ชื่อไฟล์ของสคริปต์เท่านั้น) — ไม่ต้องรอ deploy ที่มี migration ครั้งถัดไป · เทสต์ใน `backup-db.test.sh` |
| **CI** | `deploy/scripts/test/monitoring-alerting.test.sh` (job `nginx-check`) | boot prometheus + grafana + gatus จาก `monitoring.yml` ตัวจริง (digest เดียวกัน) บน compose project ทิ้งได้ port สุ่ม: Grafana healthy, rule ครบตามไฟล์, contact point + policy, annotation ไม่ถูก interpolate, ประเมินแล้วไม่มี rule health `error`, ทุกชื่อ metric ใน PromQL ของ rule มี series ใน Prometheus (ชื่อสะกดผิด = แดง; ยกเว้นเฉพาะ `NO_SERIES_IN_TEST` = metric ของ api ที่เทสต์ไม่ได้ boot; gauge backup ถูก seed ผ่าน textfile), Gatus โหลด config ครบทุก endpoint และ check ของ grafana + prometheus ผ่าน, Prometheus scrape gatus ได้, binary amd64 ของ Gatus = **`GOAMD64=v1`** (mob04 = `qemu64` ต่ำกว่า x86-64-v2 — บทเรียน sharp), `deploy/gatus-ca/pos-ca.crt` = สำเนาไบต์ต่อไบต์ของ `frontend/assets/certs/pos-ca.crt` |

กฎ:
* **webhook เป็นความลับ** — อยู่ใน `/opt/pos/.env` (ผ่าน `DEMO_ENV_FILE`) เท่านั้น · ไม่ตั้ง = Grafana/Gatus ได้ placeholder
  `http://127.0.0.1:9/…` จาก `monitoring.yml` (Grafana boot ไม่ขึ้นถ้า URL ของ Discord contact point ว่าง) → ประเมิน rule ปกติ
  แต่ส่งไม่ถึงใคร + `provision.yml` เตือน (เงียบแต่ซื่อสัตย์ เหมือน offsite backup ที่ยังไม่ตั้ง)
* 🔴 **ส่งไม่ออกระดับ network (DNS/TLS/FortiGate) = URL เต็มของ webhook (มี token) อยู่ใน `docker logs` ของ `gatus`** — Gatus log
  `err.Error()` ของ Go ซึ่งมี URL ทั้งเส้น (Grafana ก็อาจทำแบบเดียวกัน) · ห้ามวาง log ของ `gatus`/`grafana` ลง chat/ticket/PR โดยไม่ตัด
  URL ออก · ถ้าหลุด = ลบ webhook ใน Discord แล้วสร้างใหม่ (rotate) · ค่า placeholder ไม่ใช่ความลับ
* ทุก rule `execErrState: Alerting` **ห้าม `Error`** — ใน Grafana 11.2 state `Error` **ข้าม pending (`for:`)** ประเมินพลาดรอบเดียว = DatasourceError
  เข้า Discord ทันที และทุก deploy recreate Prometheus · `Alerting` รอ `for:` · และไม่มี rule ไหน `for: 0s` ด้วยเหตุเดียวกัน
* Gatus ไม่ retry เมื่อ Discord ตอบ 429 — ถ้าหลาย endpoint ล้มพร้อมกัน (สูงสุด ~9 ข้อความ) บางข้อความอาจหาย · ยอมรับได้ (Grafana ยังเตือนซ้ำทุก 4 ชม.)
* webhook มองเห็นได้ใน `docker inspect`/`docker compose config` สำหรับคนในกลุ่ม `docker` — ระดับเดียวกับ secret อื่นใน `.env`
* ใน `pos-alerts.yml`: `$ALERT_DISCORD_WEBHOOK` ถูกแทนค่าจาก env ของ Grafana · `$` ตัวจริงเขียน `$$` · annotation
  **ไม่ถูกแทนค่า** (CI ตรวจ) — ห้ามใส่ความลับ · **payload มีแค่ชื่อ rule/endpoint, label (job/instance = ชื่อ container) และ
  summary — ห้ามมีข้อมูล tenant/ลูกค้า/บิล** · ลบ rule จากไฟล์ไม่ได้ลบใน Grafana — ใส่ uid ใต้ `deleteRules:` หนึ่ง release
* Gatus: config mount เป็น**โฟลเดอร์** (`GATUS_CONFIG_PATH=/config`) ไม่ใช่ไฟล์เดี่ยว (inode เก่า, #148) · trust CA ส่วนตัวด้วย
  `SSL_CERT_DIR=/pos-ca` (Go อ่านเพิ่มจาก bundle ระบบ — **ไม่ใช่** `SSL_CERT_FILE` ที่จะแทน bundle จน TLS ไป Discord พัง) ·
  `deploy/gatus-ca/` มีแค่ public cert — **ห้าม mount `certs-ca`/`certs`** · `user: 65534`, `read_only`, `mem_limit: 64m`, ผูก `127.0.0.1:3300`
* `POS_URL` = `${GATUS_POS_URL:-https://gatus-pos-url-not-set.invalid}` (2027-01-01) — container ต่อ IP ของ host เองผ่าน port 443 ที่ publish ไว้ (SAN มี IP นี้) ·
  host อื่น (Pi 5) ตั้ง `GATUS_POS_URL=https://<ip ของ Pi>` **และ** ถ้า Pi มี CA ของตัวเอง ตั้ง `GATUS_CA_DIR=<โฟลเดอร์ที่มี ca.crt
  (public) ของ Pi>` (เช่น `/opt/pos/gatus-ca-local`, 0755 + ไฟล์ 0644) — ไม่งั้น check แรกแดงด้วย x509 error · ห้ามชี้ไปที่ volume `certs`/`certs-ca` · ไม่ตั้ง `GATUS_POS_URL` = check แดงตลอด
  (เดิมเฝ้า `mob04` เงียบ ๆ) · โฟลเดอร์ของ `GATUS_CA_DIR` ต้อง**มีก่อน deploy แรก** (ไม่มี = Docker สร้างโฟลเดอร์ว่างของ root ให้)
  แล้วค่อยใส่ `ca.crt` หลัง certgen ของ deploy แรก + `--force-recreate gatus` (ขั้นเต็ม: `docs/tutorial/pi5-full-stack-tutorial.md`)
* 🔴 **Gatus อยู่บนเครื่องเดียวกับที่มันเฝ้า — เครื่องดับทั้งเครื่อง Gatus ไม่รู้** (สิ่งเดียวที่ Healthchecks.io เคยให้) · ตั้งแต่ 2026-10-18 มี
  PC watchdog (ข้อถัดไป) เฝ้าจากนอกเครื่อง แต่**เฉพาะตอน PC ของ owner เปิดและล็อกอินอยู่** — PC ปิด = เครื่องดับไม่มีใครรู้ — **บันทึกไว้ ไม่ได้อ้างว่าทำได้**
* **PC watchdog (owner ตัดสินใจ 2026-10-18) — เฝ้า `mob04` จากนอกเครื่อง:** `deploy/scripts/pc-watchdog.ps1` รันบน Windows PC ของ owner
  ผ่าน Scheduled Task "Srisurart mob04 watchdog" ทุก 5 นาที · GET `https://172.30.58.20/health/ready` (timeout 10 วิ) · **ล้มติดกัน 2 รอบ =
  ส่ง Discord 1 ข้อความ** "mob04 /health/ready unreachable since …" · สำเร็จรอบแรกหลังประกาศ = ส่ง "mob04 back" 1 ข้อความ · ถ้า `discord.com`
  ก็ต่อไม่ได้ (PC ออฟไลน์/VPN หลุด) **ไม่นับ**เป็นความล้มของ `mob04` · TLS: ตรวจ chain กับสำเนา `pos-ca.crt` เท่านั้น (root ต้องเป็น CA ตัวนั้น —
  ไม่ปิดการตรวจ cert) · webhook อ่านจาก `D:\Beestation\Sri_POS\ops\secrets\webhook.txt` ไฟล์เดียว (ACL เฉพาะ owner, ไม่ผ่าน argv, ไม่ลง log, ไม่ commit —
  ไม่มีไฟล์ = log เตือนแล้วจบ) · state `ops\state\watchdog.json` + log `ops\logs\watchdog.log` (หมุนที่ ~1 MB) · CA `ops\bin\pos-ca.crt` (โครง ops root: §7a.1)
  🔴 **ทำงานเฉพาะตอน PC เปิดอยู่และต่อ `172.30.58.20` ได้ (VPN/Tailscale)** — PC ดับ/หลับ = ไม่มีใครเฝ้า ไม่ใช่ทางแทนเครื่องที่สอง ·
  ติดตั้ง `.\deploy\scripts\install-pc-watchdog.ps1` (ไม่ต้อง admin; ไม่เขียน webhook ให้ — พิมพ์วิธีใส่) · ถอน `.\deploy\scripts\install-pc-watchdog.ps1 -Uninstall` ·
  **Pi (2026-12-29):** `.\deploy\scripts\install-pc-watchdog.ps1 -Name pi5 -Url https://100.70.181.98/health/ready -Ca pos-ca-pi5.crt -BackupStaleHours 0`
  = task แยก "Srisurart pi5 watchdog" + `watchdog-pi5.json`/`.log` (webhook เดิม) · **ติดตั้งแล้ว 2026-12-30** · task ของ `mob04`
  (watchdog และ backup pull) ถูกปิดไว้ (Disabled) วันเดียวกัน เพราะเลิกใช้ `mob04`
  · เปลี่ยนสคริปต์/CA = รัน installer ซ้ำ (task รันสำเนาใน `ops\bin\` ไม่ใช่ไฟล์ใน repo) · host IP เปลี่ยน → ใช้พารามิเตอร์ `-Url` ใน task
* งบ RAM monitoring 832m → **896m** (gatus 64m) · รวมทั้งเครื่อง ≈ 4.3 GB จาก 6 GB
* deploy: `deploy.yml` copy `deploy/gatus/` + `deploy/gatus-ca/` (ลบไฟล์ที่หายจาก repo ด้วย เหมือน prometheus/grafana),
  `pull`/`--force-recreate`/`rm -sf` รวม `gatus`, probe `127.0.0.1:3300/api/v1/endpoints/statuses` (ไม่ผ่าน = WARNING เท่านั้น) ·
  pre-flight ใน monitoring block: ไม่มี `/opt/pos/node-textfile` หรือ `/opt/pos/scripts/backup-db.sh` ไม่ตรง (sha256) กับของ release นี้ =
  **WARNING** ชี้ไปที่ `provision.yml` (ไม่ทำให้ deploy แดง) ·
  node-exporter ถูก recreate เองเพราะ `command` เปลี่ยน · 🔴 rollback ไป SHA ก่อน release นี้ = container `gatus` ค้าง + rule ของ Grafana
  ค้างแจ้งทุก 4 ชม. — เก็บกวาดตาม §7 แถว "rollback ข้าม release alerting"
  · 🔴 แก้ส่วนนี้ = พิสูจน์ได้ด้วย deploy จริง + `.current_sha` เท่านั้น (`--check` ไม่พิสูจน์อะไร)

**ขั้นตอนบน `mob04` สำหรับ release แรกที่มี alerting (owner ทำ — agent ห้ามทำเอง · ลำดับแก้ 2026-10-13 ตามรีวิว 3 มุม):**
1. **เช็ก VM:** `df -h /` ต่ำกว่า 85% · egress ไป Discord ผ่าน FortiGate: `curl -v https://discord.com/api/v10/gateway` จาก `mob04` — ต้องได้
   HTTP 200 และ issuer ของใบ **ไม่ใช่** FortiGate (เคยบล็อก `ghcr.io` จนถึง 2026-09-29) · ไม่ผ่าน = แจ้งเตือนไม่ออกจาก VM เลย
2. **Healthchecks.io:** บัญชีนั้น**ไม่ใช่ของทีม** — ขอให้**เจ้าของบัญชี** pause หรือลบ check **ก่อน** รัน `provision.yml` (ลบ cron แล้ว check
   จะเงียบและแจ้งเตือนไปหา*เขา*) · บันทึกชื่อคนที่ทำไว้ใน handoff
3. สร้าง webhook ในช่อง Discord ของทีม (Server Settings → Integrations → Webhooks) — URL เป็นความลับ ห้ามวางใน chat/ticket/PR
4. **`DEMO_ENV_FILE` ต้องเป็นของล่าสุด:** เทียบ `sha256sum "$DEMO_ENV_FILE"` บนเครื่องที่รัน กับ `sudo sha256sum /opt/pos/.env` บน VM —
   **ไม่ตรง = หยุด** (ไฟล์เก่า = รหัส DB/etcd ผิด → deploy และ rollback พังทั้งคู่; ดึงของจริงจาก VM มาเทียบทีละคีย์ก่อน) · ตรงแล้วจึง
   **ลบ `HEALTHCHECKS_PING_URL`** และเพิ่ม `ALERT_DISCORD_WEBHOOK=<url>` — 🔴 `provision.yml` เขียนทับ `.env` ทั้งไฟล์ `DEMO_ENV_FILE` ต้องมี**ทุกคีย์**
5. ตรึง SSH host key (§7 แถว "SSH host key") และเช็กว่าเครื่องที่รันมี collection: `ansible-galaxy collection list ansible.posix`
   (`provision.yml` ใช้ `ansible.posix.authorized_key`; ไม่มี = `ansible-galaxy collection install ansible.posix`)
6. **merge `develop` → `main` ก่อน** (merge commit) — *Deploy (demo)* จะ**รอ approve** · **ยังไม่ approve** · cancel twin ที่ skip/รออยู่ (§7)
7. **ระหว่างที่ Deploy รอ:** รัน `provision.yml` เป็น `cloud` จาก **worktree สะอาดของ `origin/main`** (`git fetch && git worktree add <dir> origin/main`)
   — 🔴 ห้ามรันก่อน merge: ตอนนั้น `origin/main` ยังเป็น playbook เก่า (ติดตั้ง cron heartbeat กลับ, ไม่สร้าง `node-textfile`, ลง `backup-db.sh` เก่า) ·
   ห้าม `--diff` · ตรวจ: `sudo crontab -l -u deploy` ไม่มี heartbeat · `/opt/pos/scripts/healthcheck-ping.sh` ไม่มีแล้ว · `/opt/pos/node-textfile`
   เป็น 0755 · `sha256sum /opt/pos/scripts/backup-db.sh` = ของ `origin/main`
8. **seed gauge ของ "backup stale":** `sudo -u deploy env -i HOME=/home/deploy PATH=/usr/bin:/bin /opt/pos/scripts/backup-db.sh /opt/pos/backups`
   → rc 0 และมี `/opt/pos/node-textfile/pos_backup.prom` · ไม่ทำ = rule แดง 2 นาทีหลัง deploy (no data = Alerting) จนถึง backup 03:00
   (ทางเลือก: ซ้อม pre-migrate dump ด้วยมือด้วย `BACKUP_VOLUMES=0` ลง `/opt/pos/backups-pre-migrate` — ไม่แตะ gauge)
9. runner online (`gh api repos/NuimanLP/srisurart-pos-flutter/actions/runners`) → **approve** *Deploy (demo)*
10. ตรวจ: `cat /opt/pos/.current_sha` = SHA นั้น · log ของ run ไม่มี WARNING ของ monitoring (รวม pre-flight `provision.yml`) · tunnel
    `-L 3300:127.0.0.1:3300` เปิด Gatus: เขียวทุกตัวรวม platform-ui (403) · Grafana → Alerting → Alert rules เห็น 20 rule ไม่มี `Error`,
    "backup stale" = Normal · ทดสอบส่ง: Grafana → Contact points → `discord` → **Test** ต้องเข้าช่อง Discord
11. cancel run ของ Deploy ที่ยังรอค้าง (§7)
12. ~~ADR-0013 addendum 2026-10-13 ยัง *proposed* / `agent ร่าง`~~ — owner รับรองแล้ว (**Accepted** 2026-10-18) พร้อม addendum Semgrep และระยะเก็บ pre-migrate 30 วัน

**PDPA:** dump ใน `/opt/pos/backups-pre-migrate` มีข้อมูลลูกค้าทั้งร้าน เหมือน backup กลางคืน — เก็บ 30 วัน (run กลางคืนลบให้) บนดิสก์ VM
เดียว ไม่ออกนอกเครื่อง (PC ของ owner ดึงเฉพาะ `/opt/pos/backups` — §7a.1) · ระยะเก็บ 30 วัน owner รับรองแล้ว 2026-10-18 เช่นเดียวกับที่สำเนา pre-import เป็นการตัดสินใจของ owner

**Pi 5:** `GATUS_POS_URL=https://<ip ของ Pi>` เสมอ (ไม่ตั้ง = check แดงตลอด) · สร้าง `/opt/pos/gatus-ca-local` (owner `deploy`, 0755) **ก่อน** deploy แรก ·
หลัง deploy แรก copy `ca.crt` (public) จาก volume `certs-ca` เข้าโฟลเดอร์นั้น แล้ว `--force-recreate gatus` · webhook **แยก**จากของ `mob04` ·
ขั้นเต็มใน `docs/tutorial/pi5-full-stack-tutorial.md`

---

## 11. ใครทำอะไร (กฎคอร์ส: ทุกคนแตะ CI/CD)

| ทีม | งาน CI/CD รอบนี้ | ticket |
|---|---|---|
| `team/1` NuimanLP | GHCR push + Trivy image gate + ถอด npm + digest pin (ยกเลิก tarball) · web image + Nginx origin เดียว | **#61** `ci.4`, **#62** `ci.5` (ต่อจาก #40) |
| `team/2` LomerAlloys | #39: `changes` job + status jobs + integration ทุก PR + branch protection · monitoring stack · **service etcd** (compose + auth + mem_limit) | **#39**, **#63** `ops.1`, **#64** `ops.2` |
| `team/3` PattaraponKitcharoen | `deploy/`: Ansible provision + override + PR gate · deploy อัตโนมัติ + rollback (รวม seed key etcd, monitoring overlay) · `RuntimeConfigService` ที่อ่าน/watch etcd | **#65** `cd.1`, **#67** `cd.2`, **#66** `ops.3` (+ #44, image-scan item ย้ายไป #61) |

> แก้ 2026-09-10 หลัง scrutinize ticket: service etcd ย้ายจาก `team/3` → `team/2` เพื่อกระจายงาน
> (`team/3` ถือ Ansible ×2 + #44 อยู่แล้ว) — ตัวอ่าน (`RuntimeConfigService`) ยังเป็นของ `team/3`

รายละเอียด ticket อยู่ใน GitHub ใต้ parent #10 · spec ทั้งชุด = #60
