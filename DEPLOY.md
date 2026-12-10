# Deploy

Alur: **VM dev** build image → `docker save` → **scp** ke **VM prod** → `docker load`, buat `.env`, restore, jalankan.

Dua image (satu file tarball):
- `e-tutor-mage-search` — service (container `e-Tutor-mage-search`, port `8061`)
- `etutor-mage-db-restore` — job sekali jalan: `pg_restore` dump ke Postgres, lalu selesai (dump sudah ada di dalam image)

Semua container memakai `--network host`, jadi tidak ada docker network baru yang dibuat di VM.
`.env` tidak ada di dalam image; file itu disuntikkan saat container dijalankan (`--env-file`).

Variabel yang dipakai `docker/run.sh`:

| Variabel | Arti | Default |
|---|---|---|
| `TAG` | tag image | `latest` |
| `ENV_FILE` | file env yang disuntikkan | `api/.env` |
| `PORT` | port service | `8061` |

---

## A. VM DEV — build, save, kirim

Dari root repo di VM dev (butuh `public_schema.dump` di root repo; file ini tidak ada di git).

```bash
export TAG=<versi>                  # mis. TAG=1.0.0 (pakai versi, bukan hanya latest, agar mudah rollback)
docker/run.sh build
docker/run.sh save                  # -> dist/e-tutor-mage-search_<TAG>.tar.gz (+ .sha256), ~400 MB
```

Kirim ke VM prod dengan `scp` (ganti `<user>`, `<prod-vm>`, `<dir>`):
```bash
scp dist/e-tutor-mage-search_${TAG}.tar.gz dist/e-tutor-mage-search_${TAG}.tar.gz.sha256 \
    <user>@<prod-vm>:<dir>/dist/
scp -r docker <user>@<prod-vm>:<dir>/
scp api/.env.example api/e2e_search.py <user>@<prod-vm>:<dir>/api/
```
(Buat dulu folder tujuannya di prod: `ssh <user>@<prod-vm> "mkdir -p <dir>/dist <dir>/api"`.)
Beri tahu DevOps nilai `TAG` yang dipakai.

---

## B. VM PROD — deploy (DevOps)

Semua perintah dijalankan dari `<dir>` (folder tujuan scp). Prasyarat: Docker terpasang (`docker --version`).
Struktur di `<dir>`: `docker/`, `api/.env.example`, `api/e2e_search.py`, `dist/*.tar.gz`.

### 1. Buat `.env`
Template-nya `api/.env.example`. Salin menjadi `.env`, lalu isi:
```bash
cd <dir>
cp api/.env.example api/.env
chmod 600 api/.env
nano api/.env
```
Variabel yang **wajib diisi** (sisanya boleh dibiarkan default):

| Variabel | Isi |
|---|---|
| `PG_HOST` | private IP / host Postgres |
| `PG_PORT`, `PG_USER` | sesuai instance Postgres |
| `PG_DBNAME` | `datamart_exploration` (database harus **sudah ada**; restore tidak membuatnya) |
| `PG_PASSWORD` | password user Postgres |
| `PG_SSLMODE` | kosong, atau `require` / `verify-ca` bila instance mewajibkan SSL |
| `EMBED_URL` | URL embedding service, mis. `http://<host>:8080/v1/embeddings` |
| `EMBED_TOKEN` | token embedding service (bila ada) |
| `AWS_REGION` | region Bedrock |
| `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET` | kredensial OIDC |
| `AWS_ROLE_ARN_BRIDGE`, `AWS_ROLE_ARN_TARGET` | ARN role AWS |

Aturan format (dibaca langsung oleh `docker --env-file`): tanpa tanda kutip, tanpa `export`,
tanpa komentar di akhir baris. `.env` tidak masuk ke image dan tidak ikut git.

### 2. Load image
```bash
export TAG=<versi>                                    # sama dengan yang dipakai di VM dev
docker/run.sh load dist/e-tutor-mage-search_${TAG}.tar.gz
docker images | grep -E "e-tutor-mage-search|etutor-mage-db-restore"
```
Perintah `load` memeriksa checksum `.sha256` (bila ada di folder yang sama) sebelum memuat image.

### 3. Cek VM bisa menjangkau Postgres dan embedding service
```bash
docker/check_connectivity.sh            # membaca api/.env
# atau: docker/check_connectivity.sh /path/ke/.env
```
Script mengecek berdasarkan `.env` (Azure/AWS tidak dicek):
- **Postgres**: koneksi TCP ke `PG_HOST:PG_PORT`, lalu login + `SELECT 1`. Login diuji memakai `psql`
  bila ada di VM, atau memakai image `etutor-mage-db-restore` yang sudah di-load di langkah 2
  (`TAG` harus masih ter-export di sesi yang sama).
- **Embedding**: `POST EMBED_URL` dengan `EMBED_TOKEN`, harus HTTP 200 dan mengembalikan vektor.

Lanjut hanya bila hasilnya `Semua cek lolos.` (exit code 0). Bila gagal, perbaiki `.env`
atau akses jaringan (VPC/firewall) dulu.

### 4. Restore dump ke Postgres (sekali)
```bash
docker/run.sh restore
```
Menjalankan `pg_restore --clean` ke Postgres di `.env`, lalu container berhenti sendiri.
Perintah yang dijalankan skrip:
```bash
docker run --rm --network host --env-file api/.env etutor-mage-db-restore:$TAG
```
Dump (asalnya dari database `postgres`) di-restore ke database `PG_DBNAME` (`datamart_exploration`), schema `public`.
Ekstensi `vector` (pgvector) harus sudah aktif di database itu (`CREATE EXTENSION vector;`), karena tidak ikut di dump.
Tabel yang ada akan di-drop dan dibuat ulang. Jalankan lagi hanya bila data perlu di-restore ulang.

### 5. Jalankan service
```bash
docker/run.sh up
```
Service berjalan di port `8061` (ubah dengan `PORT=<port> docker/run.sh up`).
Perintah yang dijalankan skrip:
```bash
docker run -d --name e-Tutor-mage-search --restart unless-stopped --network host \
    --env-file api/.env -e PORT=8061 e-tutor-mage-search:$TAG
```
`.env` dibaca dari host saat container dibuat. Bila `.env` diubah, jalankan `docker/run.sh down`
lalu `docker/run.sh up` (`docker restart` tidak membaca ulang `.env`).

### 6. Verifikasi
```bash
docker ps                                   # container e-Tutor-mage-search berstatus Up (healthy)
curl http://127.0.0.1:8061/health           # {"status":"ok",...}
curl http://127.0.0.1:8061/ready            # postgres: true
python3 api/e2e_search.py                   # tes end-to-end search tabel & kolom (opsional)
```

### 7. Operasional
```bash
docker/run.sh logs      # lihat log
docker/run.sh down      # stop & hapus container
docker/run.sh up        # jalankan lagi (setelah down)
```

---

## Update versi baru
1. **VM dev**: `export TAG=<versi-baru>`, `docker/run.sh build`, `docker/run.sh save`, lalu `scp` tarball + `.sha256` ke `<dir>/dist/` di prod.
2. **VM prod**:
   ```bash
   export TAG=<versi-baru>
   docker/run.sh load dist/e-tutor-mage-search_${TAG}.tar.gz
   docker/run.sh down
   docker/run.sh up
   ```
   Restore tidak perlu diulang kecuali dump berubah.

Rollback: image versi lama masih ada di VM prod, cukup `export TAG=<versi-lama>`, `docker/run.sh down`, `docker/run.sh up`.
Hapus image lama bila disk perlu: `docker rmi e-tutor-mage-search:<versi-lama> etutor-mage-db-restore:<versi-lama>`.

## Troubleshooting singkat
| Gejala | Penyebab umum |
|---|---|
| `load` gagal "FAILED" pada checksum | file rusak saat `scp`, kirim ulang |
| `docker run` "No such image" | `TAG` di sesi ini berbeda dengan tag yang di-load (cek `docker images`) |
| `scp` "No such file or directory" | folder tujuan belum dibuat (`mkdir -p`) |
| `check_connectivity` Postgres: TCP gagal | `PG_HOST`/`PG_PORT` salah, VM tidak punya akses VPC/firewall ke Postgres |
| `check_connectivity` Postgres: login gagal | `PG_USER`/`PG_PASSWORD`/`PG_DBNAME` salah, atau perlu `PG_SSLMODE` |
| `check_connectivity` Embedding: HTTP 401/403 | `EMBED_TOKEN` salah |
| `check_connectivity` Embedding: tidak terjangkau | `EMBED_URL` salah atau firewall menutup port |
| `/ready` 503, `postgres: false` | `PG_*` salah atau Postgres tidak terjangkau dari container |
| `/ready` `degraded` | embedding / Bedrock tidak terjangkau (search jatuh ke sparse-only) |
| `restore` gagal "PG_HOST is required" | `api/.env` belum diisi atau path salah (`ENV_FILE=/path/.env docker/run.sh restore`) |
