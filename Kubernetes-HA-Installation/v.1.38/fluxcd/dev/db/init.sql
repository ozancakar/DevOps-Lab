-- Postgres ilk açılışta (veri diski boşken) bu dosyayı bir kez çalıştırır.

CREATE TABLE urunler (
  id    serial PRIMARY KEY,
  ad    text NOT NULL,
  fiyat numeric(10,2) NOT NULL
);

INSERT INTO urunler (ad, fiyat) VALUES ('Bilgisayar', 20000.00);
