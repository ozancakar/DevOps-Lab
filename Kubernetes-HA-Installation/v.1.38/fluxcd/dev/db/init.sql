-- Postgres ilk açılışta (veri diski boşken) bu dosyayı bir kez çalıştırır.

CREATE TABLE urunler (
  id    serial PRIMARY KEY,
  ad    text NOT NULL,
  fiyat numeric(10,2),
  stok  integer
);

INSERT INTO urunler (ad, fiyat, stok) VALUES ('Bilgisayar', 25000.00, 10);

-- PostgREST'in kullandığı salt okunur rol: sadece urunler tablosunu okuyabilir.
CREATE ROLE web_anon NOLOGIN;
GRANT USAGE ON SCHEMA public TO web_anon;
GRANT SELECT ON urunler TO web_anon;
