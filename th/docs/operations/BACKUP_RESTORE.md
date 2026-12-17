<!-- GLOBAL_NAV -->
<div align="right">
  <a href="../../README.md"><img src="../../../docs/assets/icons/home.svg" width="16" align="center" /> <b>หน้าหลัก</b></a> &nbsp;|&nbsp;
  <a href="../README.md"><img src="../../../docs/assets/icons/book.svg" width="16" align="center" /> <b>ดัชนีเอกสาร</b></a>
</div>
<br/>

<div align="center">
  <h1>ขั้นตอนการสำรองข้อมูล การกู้คืน และการตรวจสอบความถูกต้องฐานข้อมูล IMS</h1>
  <p><b>ไฟล์สำรองที่เข้ารหัส checksum hook คัดลอกออกนอกเครื่อง การซ้อมกู้คืน และสิ่งที่ยังต้องเสริมก่อนใช้งานจริง</b></p>
  <p>
    <a href="../../../docs/operations/BACKUP_RESTORE.md">English</a> |
    <a href="BACKUP_RESTORE.md">ไทย</a> |
    <a href="../../../zh-CN/docs/operations/BACKUP_RESTORE.md">简体中文</a>
  </p>
</div>

---

> **กลุ่มผู้อ่าน:** SRE / ทีมปฏิบัติการ และวิศวกรฐานข้อมูล
> **ขอบเขต:** ฐานข้อมูล `ims` ใน `ims-timescaledb` ส่วนฐานข้อมูล `eap_backup` เป็นสำเนาข้อมูลโรงงานที่กู้คืนมา และสคริปต์เหล่านี้ไม่ครอบคลุม
> **เป้าหมายการกู้คืน:** RTO ต่ำกว่า 15 นาที และ RPO ต่ำกว่า 1 ชั่วโมง เป็น **เป้าหมาย** ยังไม่ได้วัดจริง เมื่อใช้ `pg_dump` รายวันหรือรันเอง RPO ที่ได้จริงคือเวลานับจากการสำรองที่สำเร็จครั้งล่าสุด

---

## 1. สิ่งที่มีให้ในปัจจุบัน

| คำสั่ง | สคริปต์ | หน้าที่ |
| --- | --- | --- |
| `make backup` | `scripts/backup-db.sh` (Windows: `scripts/backup-db.ps1`) | รัน `pg_dump -Z 6` ภายใน container แล้วคัดลอกไฟล์ gzip ออกมาด้วย `docker cp` ตรวจสอบ gzip เข้ารหัสด้วย `scripts/backup-crypto.js` ลบ plaintext เขียน `backups/ims_backup_<timestamp>.sql.gz.enc` พร้อม `.sha256` คัดลอก/อัปโหลดออกนอกเครื่องถ้าตั้งค่าไว้ และลบไฟล์ `ims_backup_*` ที่เก่ากว่า 30 วัน |
| `make restore FILE=<path>` | `scripts/restore-db.sh` | รองรับ `.sql.gz` หรือ `.sql.gz.enc` สำหรับไฟล์เข้ารหัสจะตรวจ `.sha256` ข้างเคียงถ้ามี และปฏิเสธเมื่อ checksum ไม่ตรง ถอดรหัสลงไฟล์ชั่วคราวที่จำกัดสิทธิ์ ตรวจ gzip ถามยืนยัน แล้วกู้คืนลงฐานข้อมูล `ims` **ที่ใช้งานจริง** |
| `node scripts/backup-crypto.js …` | `scripts/backup-crypto.js` | คำสั่ง `encrypt`, `decrypt` หรือ `sha256` ด้วย AES-256-CBC รูปแบบ `Salted__` ที่เข้ากันได้กับ OpenSSL และ PBKDF2-HMAC-SHA256 (200000 รอบ) |
| `./scripts/dr-test.sh backup-restore` | `scripts/dr-test.sh` | สำรอง `ims` แล้วกู้คืนลงฐานข้อมูลชั่วคราว `ims_dr_test` เพื่อเปรียบเทียบ ไม่แตะฐานข้อมูลที่ใช้งานจริง |
| `./scripts/dr-verify-restore.sh …` | `scripts/dr-verify-restore.sh` | เปรียบเทียบตาราง คอลัมน์ index constraint trigger extension continuous aggregate และ policy ระหว่างสองฐานข้อมูล พร้อมตรวจช่วงจำนวนแถว และจบด้วยสถานะไม่เป็นศูนย์เมื่อพบความต่างใด ๆ |
| `node scripts/production-assurance.js --profile=dr` | `scripts/production-assurance.js` | รันการซ้อม DR และเขียนผลเป็น JSON ไฟล์เดียวไว้ที่ `docs/evidence/runtime/` |

**สิ่งที่ repository มีให้แล้ว:** การเข้ารหัส AES-256-CBC ขณะเก็บด้วย PBKDF2-HMAC-SHA256, ไฟล์ checksum SHA-256, การลบ plaintext อัตโนมัติ, การคัดลอกไปโฟลเดอร์นอกเครื่องพร้อมตรวจ checksum, upload hook และการตรวจ checksum/ถอดรหัสฝั่งกู้คืน คีย์อ่านจาก `BACKUP_ENCRYPTION_KEY`, `BACKUP_ENCRYPTION_KEY_FILE` หรือไฟล์เริ่มต้น `secrets/backup-encryption.key` ที่อยู่ใน .gitignore สคริปต์จะหยุดทันทีถ้าไม่มีคีย์ เว้นแต่ตั้ง `BACKUP_ALLOW_UNENCRYPTED=1` อย่างชัดเจนสำหรับเหตุฉุกเฉิน

**สิ่งที่ repository ยังไม่ได้ตั้งค่า:** ยังไม่มี bucket บนคลาวด์ credential ระยะไกล หรือปลายทางนอกเครื่องแบบ immutable ในค่าเริ่มต้น การคัดลอกนอกเครื่องจะทำงานเมื่อตั้ง `BACKUP_OFFSITE_DIR` หรือ `BACKUP_OFFSITE_UPLOAD_CMD` เท่านั้น ยังไม่มี **WAL archiving หรือการกู้คืนแบบเจาะจงจุดเวลา (PITR)** โฟลเดอร์ `./backups/` และ `secrets/` อยู่ใน `.gitignore` และหากทำคีย์เข้ารหัสหายจะถอดรหัสไฟล์สำรองไม่ได้

---

## 2. สำรองข้อมูล

### 2.1 ตั้งค่าคีย์เข้ารหัส

สร้างคีย์เริ่มต้นครั้งเดียว เก็บสำเนาไว้นอกสื่อสำรอง และจำกัดสิทธิ์ให้เจ้าของเท่านั้น:

```bash
mkdir -p secrets
openssl rand -base64 32 > secrets/backup-encryption.key
chmod 600 secrets/backup-encryption.key
```

`secrets/backup-encryption.key` อยู่ใน `.gitignore` ห้ามเก็บคีย์ใน git หรือไว้ข้างไฟล์สำรอง หากต้องการใช้ตำแหน่งอื่นหรือ CI secret ให้ตั้ง `BACKUP_ENCRYPTION_KEY_FILE` (พาธ) หรือ `BACKUP_ENCRYPTION_KEY` (เฉพาะ environment ของโปรเซส ไม่ควรใส่ passphrase ใน `.env`) ระบบจะไม่สำรองข้อมูลหากไม่มีคีย์

### 2.2 รันการสำรองข้อมูล

```bash
make backup
ls -lh backups/   # ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc and .sha256
```

บน Windows `make backup` เรียก `scripts/backup-db.ps1`; บน POSIX shell เรียก `scripts/backup-db.sh` ทั้งสองอ่าน `POSTGRES_USER` และ `POSTGRES_DB` จาก `.env` (ถ้าไม่มีใช้ `ims_admin` และ `ims`) dump ถูกเขียนภายใน container แล้วคัดลอกออกด้วย `docker cp` ตรวจ gzip เข้ารหัส ลบ plaintext `.sql.gz` และบันทึกความคืบหน้า/ข้อผิดพลาดลง `backups/backup.log` ต้องมี Node อยู่ใน `PATH` สำหรับการเข้ารหัสและ checksum

### 2.3 เปิดใช้การคัดลอกออกนอกเครื่อง

ตั้งปลายทางอย่างน้อยหนึ่งแบบก่อนพึ่งพาการป้องกันนอกเครื่อง:

```bash
# โฟลเดอร์ที่ mount ไว้ แผ่นดิสก์ภายนอก หรือ UNC path; สคริปต์จะคัดลอกและตรวจ checksum
export BACKUP_OFFSITE_DIR=/mnt/offsite/ims-backups

# หรือ upload hook ที่ دریافت BACKUP_FILE และ BACKUP_SHA256_FILE
export BACKUP_OFFSITE_UPLOAD_CMD='rclone copy "$BACKUP_FILE" remote:ims-backups && rclone copy "$BACKUP_SHA256_FILE" remote:ims-backups'
```

hook จะรันหลังเขียนไฟล์เข้ารหัสในเครื่องและ `.sha256` สำเร็จเท่านั้น หากจบด้วยสถานะไม่เป็นศูนย์จะถือว่าการสำรองล้มเหลว ควรใช้บัญชีปลายทางที่ลบเวอร์ชันเก่าไม่ได้ และตรวจ checksum ที่อัปโหลดแยกต่างหาก

---

## 3. กู้คืนและพิสูจน์ความถูกต้อง

### 3.1 ซ้อมก่อน (ปลอดภัย)

```bash
./scripts/dr-test.sh backup-restore
```

การซ้อมจะกู้คืนลง `ims_dr_test` แล้วรัน `dr-verify-restore.sh` จำนวนแถวอย่างเดียวพิสูจน์การกู้คืนไม่ได้ เพราะการกู้คืน TimescaleDB อาจทำ constraint, index หรือ continuous aggregate หายไป ทั้งที่จำนวนแถวยังตรง ตัวตรวจจึงเปรียบเทียบ catalog

ระหว่าง dump ฐานข้อมูลจริงยังรับข้อมูลเข้าอยู่ จำนวนแถวจึงไม่จำเป็นต้องเท่ากันพอดี สำหรับ hypertable ที่มีการเขียนต่อเนื่อง จำนวนแถวหลังกู้คืนต้องอยู่ระหว่างจำนวนที่นับก่อนและหลัง dump:

$$\text{Count}_{\text{before}} \le \text{Count}_{\text{restored}} \le \text{Count}_{\text{after}}$$

หากต้องการทดสอบไฟล์ที่เข้ารหัสจริง ให้ตรวจ checksum ถอดรหัสลงไฟล์ชั่วคราวที่จำกัดสิทธิ์ และทดสอบ gzip ก่อนกู้คืน:

```bash
node scripts/backup-crypto.js sha256 backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc
node scripts/backup-crypto.js decrypt backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc /tmp/ims_restore_test.sql.gz
gzip -t /tmp/ims_restore_test.sql.gz
rm -f /tmp/ims_restore_test.sql.gz
```

### 3.2 กู้คืนทับฐานข้อมูลที่ใช้งานจริง (ทำลายข้อมูลเดิม)

```bash
make restore FILE=backups/ims_backup_YYYYmmdd_HHMMSS.sql.gz.enc
```

`restore-db.sh` ตรวจ `.sha256` สำหรับไฟล์เข้ารหัส ถอดรหัสลงไฟล์ชั่วคราว ตรวจ gzip และถามยืนยันก่อนเขียนทับ `ims` ให้หยุดตัวที่เขียนข้อมูล (`node-red`, `alarm-api`) ก่อน เพื่อไม่ให้มีการเขียนระหว่างกู้คืน แล้วค่อยเปิดกลับและตรวจด้วย `make verify`

---

## 4. การเสริมความแข็งแรงก่อนใช้งานจริงและช่องว่างที่เหลือ

1. **ปลายทางนอกเครื่องและ credential** มี hook สำหรับคัดลอก/อัปโหลดแล้ว แต่ปลายทางระยะไกลแบบ immutable และ credential จริงขึ้นกับสภาพแวดล้อมการติดตั้งและต้องตั้งค่าเอง ทดสอบกู้คืนจากสำเนานอกเครื่อง ไม่ใช่เฉพาะโฟลเดอร์ `backups/` ในเครื่อง
2. **การเก็บรักษาคีย์** เก็บคีย์เข้ารหัสแยกจากเครื่องสำรองหรือใน secret manager ที่จำกัดสิทธิ์ และจัดทำเอกสารการหมุนคีย์ ไฟล์สำรองที่เข้ารหัสด้วยคีย์ที่หายไปจะกู้คืนไม่ได้ ไฟล์คีย์เริ่มต้นอยู่ที่ `secrets/backup-encryption.key` ต้องป้องกันด้วย ACL ของเครื่องและสำรองแยกต่างหาก
3. **การตั้งเวลาและการแจ้งเตือน** repository ไม่ได้ติดตั้งตัวตั้งเวลา ให้ใช้ Windows Task Scheduler, cron หรือ systemd timer และแจ้งเตือนเมื่อไฟล์สำรองเข้ารหัสล่าสุดเก่ากว่าเป้าหมาย RPO หรือเมื่อการสำรองจบด้วยสถานะไม่เป็นศูนย์ บน Windows `scripts/backup-db.ps1` ทำงานกับ Task Scheduler และบันทึกลง `backups/backup.log`
4. **การกู้คืนแบบเจาะจงจุดเวลา (PITR)** ทำเมื่อเป้าหมาย RPO หนึ่งชั่วโมงไม่พอเท่านั้น ต้องเพิ่ม `wal_level=replica`, `archive_mode=on` และ `archive_command` ใน command line ของ TimescaleDB ใน `docker-compose.yaml` และต้องมี base backup (`pg_basebackup`) กับที่เก็บ archive ด้วย ตอนนี้ยังไม่ได้ตั้งค่า

---

## 5. เอกสารที่เกี่ยวข้อง

- `docs/operations/DR_TEST_PLAN.md`: แผนการซ้อมและเกณฑ์ผ่าน
- `docs/operations-runbook.md`: งานปฏิบัติการประจำวันที่เกี่ยวข้องกับการกู้คืน

---

[⬅️ กลับสู่คู่มือปฏิบัติการ Runbook](../operations-runbook.md) | [<img src="../../../docs/assets/icons/home.svg" width="18" align="center" /> หน้าหลักคลังข้อมูล](../../README.md)
