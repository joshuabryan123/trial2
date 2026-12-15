# Risk Register Semesteran — Amar Bank

Aplikasi Risk Register semesteran dengan akses berbasis role (SKMR dan unit terkait), pencatatan perubahan per field, penguncian risk event, dan export Excel mengikuti format Konsol RR.

## Project yang digunakan

- Supabase project: `prototype2`
- Project ref: `paoopknirhirpbllfwxh`
- Supabase URL: `https://paoopknirhirpbllfwxh.supabase.co`
- Frontend: `index.html`
- Database schema: `supabase/schema.sql`
- Data awal: `supabase/seed_risk_catalog.sql`

Frontend menggunakan Supabase publishable key. Publishable key memang ditujukan untuk frontend; jangan pernah memasukkan `service_role` key atau secret key ke repository/browser.

## Fitur utama

- Daftar risk event tidak difilter berdasarkan tanggal.
- SKMR dapat memilih seluruh function; akun unit hanya melihat function yang ditetapkan pada profilnya.
- SKMR dapat meminta perubahan pada risk event.
- Unit hanya dapat mengedit setelah SKMR membuka jendela perubahan.
- Unit mengonfirmasi bahwa tidak ada perubahan lanjutan.
- SKMR dapat mengunci risk event; unit tidak dapat mengubah risk event yang terkunci.
- SKMR dapat membuka kembali kunci.
- Metadata tiap field menyimpan waktu dan nama pengguna yang terakhir mengubah field tersebut.
- Summary menampilkan ringkasan status dan rating tanpa trend line 6 bulan.
- Export Excel tersedia setelah seluruh risk event pada function terkunci.

## Setup Supabase

Schema dan seed untuk project `prototype2` telah diterapkan. File SQL tetap disimpan di repository sebagai dokumentasi dan untuk kebutuhan setup ulang pada project pengembangan lain.

Jika menyiapkan project baru, jalankan berurutan:

1. `supabase/schema.sql` melalui Supabase SQL Editor.
2. `supabase/seed_risk_catalog.sql` melalui Supabase SQL Editor.

Seed menggunakan `ON CONFLICT DO NOTHING`; data existing tidak akan ditimpa.

## Setup akun

1. Buat akun pengguna melalui **Supabase Dashboard → Authentication → Users**.
2. Ambil UUID pengguna yang dibuat.
3. Tambahkan profil melalui SQL Editor. Nama unit harus sama persis dengan salah satu nama di bawah.

### Akun SKMR

```sql
INSERT INTO public.profiles (id, display_name, role, unit_name)
SELECT id, 'SKMR', 'skmr', NULL
FROM auth.users
WHERE email = 'skmr@example.com';
```

### Akun unit (contoh Abadi)

```sql
INSERT INTO public.profiles (id, display_name, role, unit_name)
SELECT id, 'Tim Abadi', 'unit', 'Abadi'
FROM auth.users
WHERE email = 'abadi@example.com';
```

Nama unit yang valid:

- Tunaiku
- Abadi
- Amar Bank Bisnis
- Cyber Security
- Data Analyst
- Engineering
- IT GRC
- IT Infra
- IT Ops
- Product & Design
- IT Project

## Menjalankan frontend

Aplikasi merupakan static frontend. Buka `index.html` melalui local web server atau deploy sebagai static site. Pastikan URL dan publishable key pada konstanta konfigurasi frontend menunjuk ke project `prototype2`.

## Keamanan dan catatan operasional

- Row Level Security aktif pada tabel `profiles`, `risk_catalog`, dan `risk_state`.
- Database trigger memvalidasi status workflow, membatasi kolom yang dapat diedit oleh unit, dan mencatat perubahan field di sisi database.
- Jangan membagikan service-role key, password pengguna, atau secret key.
- Karena seed memuat data risk event internal, repository ini sebaiknya menggunakan visibility **Private** dan hanya dibagikan kepada pihak yang berwenang.
- Metadata audit menyimpan perubahan terakhir setiap field (waktu, nama pengguna, dan role), bukan snapshot seluruh versi terdahulu.
