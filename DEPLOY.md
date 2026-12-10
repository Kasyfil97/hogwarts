# Deploy ke VM

Dua image: `planner-db-restore` (restore dump ke Postgres, sekali jalan) dan `e-tutor-mage-search` (service, container `e-Tutor-mage-search`).
Semua container memakai `--network host`, jadi tidak ada docker network baru yang dibuat.

## 1. Buat `.env`
Template-nya `api/.env.example`. Salin menjadi `.env`, lalu isi:
```bash
cd <path-repo>
cp api/.env.example api/.env
chmod 600 api/.env
nano api/.env
```
Variabel yang **wajib diisi** (sisanya boleh dibiarkan default):

| Variabel | Isi |
|---|---|
| `PG_HOST` | private IP / host Postgres |
| `PG_PORT`, `PG_DBNAME`, `PG_USER` | sesuai instance Postgres |
| `PG_PASSWORD` | password user Postgres |
| `PG_SSLMODE` | kosong, atau `require` / `verify-ca` bila instance mewajibkan SSL |
| `EMBED_URL` | URL embedding service, mis. `http://<host>:8080/v1/embeddings` |
| `EMBED_TOKEN` | token embedding service (bila ada) |
| `AWS_REGION` | region Bedrock |
| `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET` | kredensial OIDC |
| `AWS_ROLE_ARN_BRIDGE`, `AWS_ROLE_ARN_TARGET` | ARN role AWS |

Aturan format (dibaca langsung oleh `docker --env-file`): tanpa tanda kutip, tanpa `export`,
tanpa komentar di akhir baris. `.env` tidak masuk ke image dan tidak ikut git.

## 2. Cek VM bisa menjangkau Postgres dan embedding service
```bash
docker/check_connectivity.sh            # membaca api/.env
# atau: docker/check_connectivity.sh /path/ke/.env
```
Script mengecek berdasarkan `.env` tadi (Azure/AWS tidak dicek):
- **Postgres**: koneksi TCP ke `PG_HOST:PG_PORT`, lalu login + `SELECT 1` bila `psql` tersedia
  (atau image `planner-db-restore` sudah di-build). Bila keduanya tidak ada, hanya TCP yang dicek.
- **Embedding**: `POST EMBED_URL` dengan `EMBED_TOKEN`, harus HTTP 200 dan mengembalikan vektor.

Lanjut hanya bila hasilnya `Semua cek lolos.` (exit code 0). Bila gagal, perbaiki `.env`
atau akses jaringan (VPC/firewall) dulu.

## 3. Siapkan file dan Docker
- Docker terpasang: `docker --version`.
- File `public_schema.dump` ada di root repo (tidak ada di git, salin manual:
  `scp public_schema.dump user@vm:<path-repo>/`).

## 4. Build image
```bash
docker/run.sh build
```
Setelah image `planner-db-restore` ada, langkah 2 bisa diulang untuk menguji login Postgres
tanpa perlu memasang `psql` di VM.

## 5. Restore dump ke Postgres (sekali)
```bash
docker/run.sh restore
```
Menjalankan `pg_restore --clean` ke Postgres di `.env`, lalu container berhenti sendiri.
Tabel yang ada akan di-drop dan dibuat ulang. Jalankan lagi hanya bila data perlu di-restore ulang.

## 6. Jalankan service
```bash
docker/run.sh up
```
Service berjalan di port `8061` (ubah dengan `PORT=<port> docker/run.sh up`).

## 7. Verifikasi
```bash
docker ps                                   # container e-Tutor-mage-search berstatus Up (healthy)
curl http://127.0.0.1:8061/health           # {"status":"ok",...}
curl http://127.0.0.1:8061/ready            # postgres: true
python3 api/e2e_search.py                   # tes end-to-end search tabel & kolom
```

## 8. Operasional
```bash
docker/run.sh logs      # lihat log
docker/run.sh down      # stop & hapus container
docker/run.sh up        # jalankan lagi (setelah down)
```
Update kode: `git pull` → `docker/run.sh build` → `docker/run.sh down` → `docker/run.sh up`.
Restore tidak perlu diulang kecuali dump berubah.

## Troubleshooting singkat
| Gejala | Penyebab umum |
|---|---|
| `check_connectivity` Postgres: TCP gagal | `PG_HOST`/`PG_PORT` salah, VM tidak punya akses VPC/firewall ke Postgres |
| `check_connectivity` Postgres: login gagal | `PG_USER`/`PG_PASSWORD`/`PG_DBNAME` salah, atau perlu `PG_SSLMODE` |
| `check_connectivity` Embedding: HTTP 401/403 | `EMBED_TOKEN` salah |
| `check_connectivity` Embedding: tidak terjangkau | `EMBED_URL` salah atau firewall menutup port |
| `/ready` 503, `postgres: false` | `PG_*` salah atau Postgres tidak terjangkau dari container |
| `/ready` `degraded` | embedding / Bedrock tidak terjangkau (search jatuh ke sparse-only) |
| `restore` gagal "PG_HOST is required" | `api/.env` belum diisi atau path salah (`ENV_FILE=/path/.env docker/run.sh restore`) |
