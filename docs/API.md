# Freeband veri sözleşmesi (v1)

> **2026-11-14:** hesap sunucusu (REST API, web paneli, davet) kaldırıldı; kimse kullanmıyordu. Bu belgede yalnız veri sözleşmesi (`freeband.v1` gövdeleri) geçerli: uygulamanın telefondan gönderdiği webhook'lar ve CSV/JSON dışa aktarma aynı gövdeleri kullanıyor. Uç noktaları, kimlik doğrulamayı ve paneli anlatan bölümler artık tarihî.

Uygulama, webhook'lar ve Cloudflare hub aynı JSON biçimini kullanır. Zamanlar ISO 8601 UTC (`2026-10-13T20:59:41Z`).

Sözleşme `freeband.v1` içinde yalnız **ekleyerek** büyür: yeni tür, yeni olay ya da yeni isteğe bağlı alan gelebilir; var olan alanın anlamı değişmez. Alıcılar (hub ve webhook sunucuları) **tanımadıkları türleri ve alanları yok sayar**, gövdeyi reddetmez.

## Örnek (sample) türleri

| `type` | Alanlar | Anlamı | Yazma kuralı |
|---|---|---|---|
| `live` | `steps`, `calories`, `heart_rate`, `standing_hours?` | Bandın canlı istatistik olayı (Health 8/47). `steps` ve `calories` o güne ait **kümülatif** toplam; `heart_rate` anlık, 0 ise ölçülmedi. | ekle ya da yok say |
| `battery` | `level` | Pil yüzdesi (System 2/1). | ekle ya da yok say |
| `minute` | `steps`, `heart_rate?`, `spo2?`, `stress?`, `active_calories?`, `distance_m?` | Aktivite dosyasından bir dakika. `ts` dakikanın başı. | üzerine yaz |
| `sleep` | `end`, `is_nap`, `minutes`, `wake_count`, `efficiency`, `stages`, `hr_min`, `spo2_avg`, `spo2_min`, `hrv_rmssd?` | Bir uyku oturumu. `ts` yatış, `end` kalkış. | üzerine yaz |
| `score` | `date`, `sleep`, `recovery`, `strain`, `rhr`, `hrv_rmssd`, `confidence`, `contributors`, `algo` | Uygulamanın o gün için hesapladığı skorlar. `ts` o günün yerel gece yarısı. | üzerine yaz |
| `workout` | `end`, `sport`, `active_s`, `distance_m?`, `steps?`, `active_calories?`, … | Bir antrenmanın özeti. `ts` başlangıç. | üzerine yaz |
| `reading` | `kind`, `value` | Tek bir ölçüm: elle başlatılan ya da Mi Fitness'tan içe aktarılan. | üzerine yaz |
| `day` | `date`, `steps`, `sleep_min`, `sleep_score`, … | Uygulamanın o gün için ekranda gösterdiği toplamlar. `ts` o günün yerel gece yarısı. | üzerine yaz |

`workout`, `reading` ve `day` şimdilik yalnız telefondan dışa aktarmada var (aşağıda, "Telefondan dışa aktarma"); webhook'lar göndermez.

`?` ile işaretli alanlar ölçülmediyse gönderilmez (ya da `null` gönderilir). İşaretsiz alanlar her zaman vardır; aşağıda "null olabilir" denenler ölçülmediyse `null` olur.

Bir kullanıcının birden fazla bandı olabilir (ör. Band 10 ve Band 10 Pro). Her gövde tek bir banda aittir ve `device.id` ile tanımlanır. Her örnek `(device.id, type, ts)` ile tekildir:

- `live` ve `battery`: aynı üçlü tekrar gelirse yok sayılır (ilk değer kalır).
- `minute`, `sleep`, `score`: aynı üçlü tekrar gelirse **son yazan kazanır**; satırın tamamı yenisiyle değişir (yeni gövdede olmayan isteğe bağlı alan silinir). Değişmeden gelen satır tekrar sayılır. Uygulama bir günü ya da geceyi yeniden çözdüğünde aynı `ts` ile yeniden gönderir.

### `minute`

Yalnız boş olmayan dakikalar gönderilir (adım > 0 ya da en az bir ölçüm var). Bir gövdede en fazla bir günün dakikaları önerilir (en fazla 1440 örnek).

| Alan | Tür | Aralık |
|---|---|---|
| `ts` | zaman | dakika başı, saniye ve milisaniye 0 |
| `steps` | tam sayı | 0–1000 |
| `heart_rate?` | tam sayı, bpm | 30–220 |
| `spo2?` | tam sayı, % | 70–100 |
| `stress?` | tam sayı | 1–100 |
| `active_calories?` | tam sayı, kcal | 0–100 |
| `distance_m?` | tam sayı, metre | 0–1000 |

```json
{ "type": "minute", "ts": "2026-10-13T07:42:00Z", "steps": 112, "heart_rate": 96, "spo2": 97, "stress": 34, "active_calories": 6, "distance_m": 84 }
```

### `sleep`

Gece, uyanılan güne (`end`'in yerel gününe) aittir. Kimlik `ts` (yatış) olduğu için uygulama aynı oturumu hep aynı `ts` ile göndermeli.

| Alan | Tür | Aralık |
|---|---|---|
| `ts` | zaman | yatış |
| `end` | zaman | kalkış; `ts`'den sonra, en fazla 24 saat sonra |
| `is_nap` | boolean | kısa uyku (şekerleme) mi |
| `minutes` | `{ "deep", "light", "rem", "awake" }` | her biri 0–1440 tam sayı dakika, toplamı en fazla 1440 |
| `wake_count` | tam sayı | 0–255 |
| `efficiency` | tam sayı, % | 0–100 |
| `stages` | `[[offset_min, stage, dur_min], …]` | `offset_min` yatıştan bu yana dakika (sıralı), `stage` `deep`, `light`, `rem` ya da `awake`, `dur_min` ≥ 1; evre oturumun dışına taşamaz; en fazla 1440 evre; evre yoksa `[]` |
| `hr_min` | tam sayı, bpm | 30–220, null olabilir |
| `spo2_avg` | sayı, % | 70–100 (ondalık olabilir), null olabilir |
| `spo2_min` | tam sayı, % | 70–100, `spo2_avg`'den büyük olamaz, null olabilir |
| `hrv_rmssd?` | sayı, ms | 1–300 (ondalık olabilir); yalnız RR varsa |

```json
{
  "type": "sleep", "ts": "2026-10-12T20:41:00Z", "end": "2026-10-13T04:12:00Z", "is_nap": false,
  "minutes": { "deep": 82, "light": 241, "rem": 96, "awake": 32 },
  "wake_count": 3, "efficiency": 93,
  "stages": [[0, "light", 14], [14, "deep", 38], [52, "light", 61], [113, "rem", 22]],
  "hr_min": 48, "spo2_avg": 96.4, "spo2_min": 91, "hrv_rmssd": 42
}
```

### `score`

| Alan | Tür | Aralık |
|---|---|---|
| `ts` | zaman | `date` gününün telefonun saat dilimindeki gece yarısı, UTC olarak (İstanbul'da `2026-10-13` için `2026-10-12T21:00:00Z`); UTC gece yarısından en fazla 14 saat önce, 12 saat sonra |
| `date` | `YYYY-MM-DD` | telefonun yerel günü |
| `sleep` | tam sayı | 0–100, null olabilir (süre yoksa skor yok) |
| `recovery` | tam sayı | 0–100, null olabilir |
| `strain` | sayı | 0–21 (ondalık olabilir), null olabilir |
| `rhr` | tam sayı, bpm | 30–220, null olabilir |
| `hrv_rmssd` | sayı, ms | 1–300, null olabilir |
| `confidence` | `{ "sleep", "recovery", "strain" }` | her biri `high`, `medium`, `low` ya da `none` |
| `contributors` | dizi | en fazla 32 katkı (aşağıda) |
| `algo` | metin | algoritma sürümü, en fazla 40 karakter, `A–Z a–z 0–9 . _ / + -` (ör. `freeband-score/1`) |

Katkı nesnesi: `key` gerekli (küçük harfli ad, en fazla 32 karakter, `a–z 0–9 _`, ör. `duration`, `hrv`, `rhr`); diğerleri isteğe bağlı: `score` (`sleep`, `recovery` ya da `strain`), `weight` (0–100), `value` (kendi biriminde ham değer ya da `null`), `unit` (en fazla 12 karakter, ör. `min`, `ms`, `bpm`, `%`), `subscore` (0–100 ya da `null`), `baseline` (14 günlük bazal, `value` ile aynı birimde, ya da `null`), `note` (en fazla 120 karakter, ör. güven gerekçesi "RR yok"). Bilinmeyen katkı alanları atılır.

```json
{
  "type": "score", "ts": "2026-10-12T21:00:00Z", "date": "2026-10-13",
  "sleep": 82, "recovery": 64, "strain": 11.4, "rhr": 54, "hrv_rmssd": 41.5,
  "confidence": { "sleep": "high", "recovery": "medium", "strain": "low" },
  "contributors": [
    { "score": "sleep", "key": "duration", "weight": 35, "value": 431, "unit": "min", "subscore": 88, "baseline": 418 },
    { "score": "recovery", "key": "hrv", "weight": 40, "value": null, "subscore": null, "note": "RR yok" }
  ],
  "algo": "freeband-score/1"
}
```

### `workout`

Bandın özet dosyasından (`docs/ACTIVITY.md` 6.6) ya da içe aktarılan Mi Fitness geçmişinden bir antrenman. Değerler uygulamanın antrenman sayfasındakilerdir. Bandın o spor için ölçmediği alan gönderilmez. Antrenman başladığı güne aittir.

| Alan | Tür | Anlamı |
|---|---|---|
| `ts`, `end` | zaman | başlangıç ve bitiş |
| `sport` | metin | `outdoor_running`, `trail_running`, `treadmill`, `walking`, `outdoor_walking`, `indoor_walking`, `hiking`, `trekking`, `outdoor_cycling`, `indoor_cycling`, `freestyle`, `indoor_fitness`, `hiit`, `rowing`, `elliptical`; başka bir ad da gelebilir |
| `active_s` | tam sayı, saniye | duraklamalar olmadan süre; uygulamanın "Süre" dediği |
| `distance_m?` | tam sayı, metre | koşu bandında elle düzeltilmişse düzeltilmiş mesafe |
| `steps?` | tam sayı | |
| `active_calories?`, `total_calories?` | tam sayı, kcal | hareketle yakılan ve toplam |
| `hr_avg?`, `hr_max?`, `hr_min?` | tam sayı, bpm | |
| `pace_avg?`, `pace_best?` | tam sayı, s/km | `pace_best` en hızlısı |
| `speed_avg?`, `speed_max?` | sayı, km/sa | en çok iki ondalık |
| `cadence_avg?`, `cadence_max?` | tam sayı, adım/dk | |
| `aerobic_effect?`, `anaerobic_effect?` | sayı | antrenman etkisi, en çok iki ondalık |
| `vo2max?` | tam sayı | |
| `recovery_h?` | tam sayı, saat | önerilen toparlanma süresi |
| `load?`, `vitality?` | tam sayı | antrenman yükü ve canlılık puanı |

```json
{
  "type": "workout", "ts": "2026-10-13T15:30:00Z", "end": "2026-10-13T16:15:40Z", "sport": "outdoor_running",
  "active_s": 2700, "distance_m": 7210, "steps": 6900, "active_calories": 480, "total_calories": 534,
  "hr_avg": 148, "hr_max": 171, "hr_min": 96, "pace_avg": 374, "pace_best": 338, "speed_avg": 9.61,
  "aerobic_effect": 3.1, "load": 88
}
```

### `reading`

| Alan | Tür | Anlamı |
|---|---|---|
| `ts` | zaman | ölçüm anı |
| `kind` | metin | `heart_rate`, `spo2`, `stress` ya da `temperature` |
| `value` | sayı | bpm, %, 1–100 ya da °C |

Mi Fitness'ın kan oksijeni ve stres ölçümleri de (yaklaşık 10 dakikada bir) böyle saklanır, `minute` içinde değil.

```json
{ "type": "reading", "ts": "2026-10-13T09:12:07Z", "kind": "spo2", "value": 97 }
```

### `day`

Uygulamanın bir gün için gösterdiği sayılar. **Dakikaların toplamı günün toplamı olmayabilir:** Bugün ve Eğilimler geçmiş günler için bandın (ya da Mi Fitness'ın) kendi günlük özetini gösterir, dakikalar eksik kalmış olabilir. O yüzden toplamlar ayrı bir kayıttır.

`date` ve `type` dışındaki her değer `null` olabilir: uygulama da o gün için bir şey göstermiyordur.

| Alan | Tür | Nereden |
|---|---|---|
| `ts` | zaman | `date` gününün kendi saat dilimindeki (`tz_offset_min`) gece yarısı |
| `date` | `YYYY-MM-DD` | bandın yerel günü |
| `steps` | tam sayı | günlük özet; birden çok özet varsa en büyüğü. Bugün için özet, dakika toplamı ve son canlı okumadan en büyüğü |
| `active_calories`, `total_calories` | tam sayı, kcal | günlük özet. `total_calories` bandın ikinci kalori değeri [TAHMİN] (`docs/ACTIVITY.md`, slot 13); uygulama göstermez |
| `moving_min` | tam sayı, dk | bandın "Hareket" dakikaları (dakikaların etkinlik düzeyinden) |
| `active_min` | tam sayı, dk | uygulamanın "Aktif dakika"sı: nabız bölgeleri 1–5 |
| `stood_hours` | tam sayı | ayakta geçen saat sayısı |
| `sleep_min` | tam sayı, dk | o gün biten gece: uykuda geçen süre |
| `nap_min` | tam sayı, dk | o gün biten öbür uykular, yatakta geçen süreyle; skoru olmayan günde `null` |
| `sleep_score`, `recovery`, `strain`, `rhr`, `hrv_rmssd` | `score` gibi | günün skorları. `rhr` skorda yoksa bandın günlük özetinden |
| `hr_avg`, `hr_min`, `hr_max` | tam sayı, bpm | günlük özet |
| `stress_avg`, `stress_min`, `stress_max` | tam sayı | günlük özet |
| `spo2_avg` | sayı, % | gecenin ortalaması, yoksa günlük özet |
| `spo2_min`, `spo2_max` | tam sayı, % | günlük özet |
| `training_load`, `training_load_week` | tam sayı | günlük özet |
| `vitality`, `recovery_h` | tam sayı | günlük özet: birikmiş canlılık puanı, toparlanma saati |
| `workouts`, `workout_s` | tam sayı | o gün başlayan antrenmanların sayısı ve toplam `active_s` değeri; yoksa 0 |

### Geçerli ölçüm aralıkları

Nabız **30–220** bpm, SpO2 **70–100** %, stres **1–100**. `minute`, `sleep` ve `score` bu aralığın dışını kabul etmez. `live.heart_rate` geriye uyum için 0–250 kabul edilir (0 = ölçülmedi), ama hub'ın özetleri ve paneli yalnız 30–220 arasını nabız sayar.

## Gönderim gövdesi (uygulama → hub, uygulama → webhook)

```json
{
  "schema": "freeband.v1",
  "event": "sync.completed",
  "device": {
    "id": "5B0E2C9A-4C7D-4F57-9A39-2D2B1D9E8A10",
    "name": "Xiaomi Smart Band 10 Pro D9B9",
    "model": "band10pro",
    "app_version": "0.4 (8)",
    "tz": "Europe/Istanbul"
  },
  "sent_at": "2026-10-13T21:00:02Z",
  "summary": {
    "date": "2026-10-13",
    "steps": 8421,
    "calories": 312,
    "heart_rate_last": 74,
    "battery": 46
  },
  "samples": [
    { "type": "live", "ts": "2026-10-13T20:59:41Z", "steps": 8421, "calories": 312, "heart_rate": 74, "standing_hours": 9 },
    { "type": "battery", "ts": "2026-10-13T20:59:40Z", "level": 46 },
    { "type": "minute", "ts": "2026-10-13T20:58:00Z", "steps": 12, "heart_rate": 74 }
  ]
}
```

- `event`:
  - `sync.completed`: bandın bekleyen bütün dosyaları okundu.
  - `sync.partial`: senkron yarıda kaldı (ör. "20 dosyadan 12'si"). Gövdedeki örnekler geçerlidir ve saklanır; kalanı sonraki senkronda gelir. Bu senkron başarılı sayılmaz. `minute`/`sleep`/`score` üzerine yazıldığı için aynı veriyi tekrar göndermek güvenlidir.
  - `ping`: yalnız webhook testi.
- `device.id`: uygulamanın her bant için bir kez ürettiği rastgele UUID (bandın MAC'i ya da seri numarası değil). `device.model`: `band10` ya da `band10pro`.
- `summary.date` cihazın saat dilimindeki gün.
- Bir gövdede en fazla 5000 örnek, en fazla 512 KB. Bir günün dakikaları (en fazla 1440) bir gövdeye sığar; birden çok gün için birden çok gövde gönderin.

## Telefondan dışa aktarma

Ayarlar › Veri › "İçe aktarma ve yedek" › "Verilerimi kaydet" iki dosyadan birini yazar. İkisinde de telefonda saklanan **bütün günler** ve aynı kayıtlar vardır: yukarıdaki türler, bütün bantlardan. Freeband'e geri getirmek için olan dosya bu değil, tam yedektir (`docs/BACKUP.md`).

Dosyada **olmayanlar:** bandın anahtarı ve Bluetooth adresi, webhook'lar, profil, bandın ham dosyaları, uykunun tek tek nabız ve RR değerleri, aynı uykuyu anlatan ikinci dosya (uygulama yalnız birini kullanır).

### Her kayda eklenenler

| Alan | Hangi kayıtta | Anlamı |
|---|---|---|
| `device_id` | hepsi | bandın `devices` içindeki `id`'si |
| `date` | hepsi | kaydın uygulamada göründüğü gün. Uyku uyanılan güne, antrenman başladığı güne aittir. Tabloları birbirine bununla (ve `device_id` ile) bağlayın |
| `tz_offset_min` | hepsi | o kaydın saat dilimi, UTC'nin kaç dakika doğusu: `ts` + bu = yerel saat |
| `source` | `minute`, `sleep`, `workout`, `reading`, `day` | `band`: bandın kendi kaydı. `mifitness`: içe aktarılmış. `mixed`: ikisi birden; uygulama "Bir kısmı Mi Fitness'tan içe aktarıldı" der |
| `asleep_min` | `sleep` | uykuda geçen dakika: derin + hafif + REM; band evreleri ayırmadıysa yataktaki süre eksi uyanık |

- **Ölçülmeyen evre 0 değildir.** Dışa aktarmada bandın ayırmadığı evre (`minutes` içindeki `deep`, `light`, `rem`, `awake`) ve bilinmeyen `wake_count` `null`'dur, CSV'de boş hücre; 0 "ölçüldü, yoktu" demektir. REM'siz evreler olabilir. Webhook'ta bu alanlar her zaman sayıdır, orada bilinmeyen de 0 gelir.
- Bir dakikanın `source` değeri gününkidir: karışık bir günde dakikanın hangisinden geldiği saklanmaz.
- `score`'un `source`'u yoktur, onu hep Freeband hesaplar; neye dayandığı `day` kaydında yazar. `live` ve `battery` hep banttandır.
- `live`, `battery` ve `score` için `date` ve `tz_offset_min` telefonun o andaki saat dilimindendir. Öbürlerinde bandın (ya da Mi Fitness kaydının) saat dilimidir. `reading` kendi saat dilimini saklamaz: gününün öbür kayıtlarınınkini taşır, yoksa telefonunkini.

### JSON

`freeband-json-<tarih>.zip` içinde tek dosya, `freeband.json`. Zip, çünkü iki yılın dakikaları 100 MB'ı aşan metindir ve neredeyse hepsi tekrardır.

```json
{ "schema": "freeband.v1", "exported_at": "2026-10-13T21:00:02Z", "app_version": "0.4 (8)", "tz": "Europe/Istanbul",
  "devices": [{ "id": "5B0E…", "name": "Xiaomi Smart Band 10 Pro 5E6F", "model": "band10pro" }],
  "samples": [], "minutes": [], "sleep": [], "scores": [], "workouts": [], "readings": [], "days": [] }
```

`samples` `live` ve `battery` kayıtlarıdır; öbür listeler adlarının türünü taşır. Her liste vardır, boş olabilir. Her kayıt kendi satırındadır, böylece büyük bir dosya satır satır da okunabilir.

### CSV

`freeband-csv-<tarih>.zip` içinde **tablo başına bir CSV:** `days.csv`, `minutes-<yıl>.csv`, `sleep.csv`, `scores.csv`, `workouts.csv`, `readings.csv`, `samples.csv`, `devices.csv`.

- **Neden ayrı dosyalar?** Bir gecenin, bir dakikanın ve bir antrenmanın sütunları ortak değildir. Tek tabloda satırların çoğu hücresi boş olur, her satırın anlamı da `type`'a göre değişirdi; hesap tablosunda ne toplanır ne sıralanır. Eski sunucunun `export.csv`'si de aynı sebeple dosya başına tek tabloydu. Zip hepsini yine tek dosyada tutar.
- **Neden yıl başına bir dakika dosyası?** Bir yıl en çok 527 040 dakikadır; Excel bir sayfada 1 048 576 satır açar. Yıl `date`'in yılıdır. Dakikası olmayan yılın dosyası yoktur; öbür dosyalar boşken de başlık satırıyla vardır.
- UTF-8, virgül, RFC 4180 (satır sonu `\r\n`, gerekirse tırnak), ondalık ayırıcı nokta. Olmayan değer boş hücredir.
- Sütun adları JSON'daki alan adlarıdır. Ek olarak `device_name` ve hesap tablosunun tarih olarak tanıdığı yerel saat vardır: `local_time` ve bitişi olanlarda `local_end` (`2026-10-13 10:42:00`).
- İç içe alanlar açılır: `minutes` → `deep_min`, `light_min`, `rem_min`, `awake_min`; `confidence` → `sleep_confidence`, `recovery_confidence`, `strain_confidence`. `stages` ve `contributors` hücreleri JSON metnidir.
- `type` sütunu yalnız `samples.csv`'dedir: orada iki tür var.

### Cihazda denendi

[ÖLÇÜM] iPhone, deneme sürümü 0.5.3 (190), 2026-12-25, Smart Band 9 ve Mi Fitness'tan içe aktarılmış gerçek bir geçmiş:

- İki dosyada da 625 gün ve skor, 425 343 dakika, 657 uyku, 29 antrenman, 1643 tekil ölçüm, 95 canlı ve pil okuması var. Zip'ler 3,6 MB (CSV) ve 2,5 MB (JSON).
- CSV ile JSON hücre hücre karşılaştırıldı: 4 733 865 değer, farklı olan yok.
- 623 gün `mifitness`, 2 gün `mixed`.
- 315 uykuda REM, 87 uykuda (29 gece, 58 kısa uyku) bütün evreler boş. Bir önceki deneme sürümü (188) bunları 0 yazıyordu; onun dosyalarında 0 "ölçülmedi" de demek olabilir.
- Dosyalarda bandın Bluetooth adresi ve anahtarı yok.
- Bu sürümde dosya adındaki `<tarih>` UTC günüydü: gece 3'te yapılan dosyanın adında bir önceki gün yazıyordu. Sonraki sürümlerde telefonun saat dilimindeki gündür.

[ÖLÇÜM] Aynı iPhone, deneme sürümü 0.5.3 (198), 2026-12-25: dört gün (2025-08-20, 2026-06-15, 2026-12-10, 2026-12-24) uygulamanın ekranında `days.csv` ile karşılaştırıldı. Adım, aktif kalori, hareket, uyku süresi, dinlenme nabzı, nabız aralığı ve üç skor hepsinde aynı; son günde stres, kan oksijeni ve uyku evreleri de. Yerel saatle 03:34'te (UTC'de bir önceki gün) yapılan CSV'nin adında `2026-12-25` yazıyor.

## Webhook imzası

Her istek şu başlıklarla gelir:

| Başlık | Değer |
|---|---|
| `Content-Type` | `application/json` |
| `X-Freeband-Event` | `sync.completed`, `sync.partial` ya da `ping` |
| `X-Freeband-Delivery` | rastgele UUID |
| `X-Freeband-Signature` | `sha256=<hex>`: gövdenin HMAC-SHA256'sı, anahtar webhook'un gizli değeri |

Alıcı imzayı ham gövde üzerinden doğrulamalı. Uygulama webhook'ları yalnız `https://` adreslere gönderir. Aynı örnek birden çok kez gelebilir: alıcı `(device.id, type, ts)` ile tekilleştirmeli; `minute`, `sleep` ve `score` için son geleni saklamalı.

## Hub API

Taban adres: `https://freeband.cobanov.dev` (geliştirmede `http://localhost:8787`). Kimlik doğrulama `Authorization: Bearer fb_<token>`.

| Yöntem | Yol | Açıklama |
|---|---|---|
| `POST` | `/v1/accounts` | Yeni hesap. Gövde `{ "device_name": "...", "tz": "Europe/Istanbul", "invite": "..." }`; `invite` sunucu yöneticisinin verdiği davet kodudur (yanlışsa `403 invalid_invite`). Cevap `{ "account_id", "token", "web_url" }`; token yalnız bir kez döner. IP başına sınırlı. |
| `GET` | `/v1/me` | Hesap bilgisi, tür başına kayıt sayıları (`samples: { live, battery, minute, sleep, score, total }`) ve bilinen cihazlar (`devices: [{ id, name, model, last_seen }]`). |
| `POST` | `/v1/ingest` | Gönderim gövdesi (yukarıda). Cevap `{ "accepted", "duplicates" }`; hub'ın tanımadığı türde örnek varsa `"ignored"` da gelir. `accepted` yeni ya da değişen satır sayısı, `duplicates` değişmeden gelenler. En az bir satır yazıldıysa hub'ın doğruladığı gövde, gövdenin `event`'iyle hesabın sunucu webhook'larına iletilir (tanınmayan türler iletilmez). |
| `GET` | `/v1/samples?device=&type=live&from=&to=&limit=` | Canlı ve pil örnekleri, zamana göre artan, en fazla 5000. `device` verilmezse tüm cihazlar; her örnek `device_id` taşır. |
| `GET` | `/v1/minutes?device=&from=&to=&limit=&after=` | Dakikalar, `ts`'ye göre artan. Varsayılan 1440, en fazla 5000. |
| `GET` | `/v1/sleep?device=&from=&to=&limit=&after=` | Uyku oturumları; `from`/`to` **kalkış zamanına** (`end`) uygulanır, sıra da `end`'e göredir. Varsayılan 100, en fazla 1000. |
| `GET` | `/v1/scores?device=&from=YYYY-MM-DD&to=YYYY-MM-DD&limit=&after=` | Günlük skorlar, kendi `date` alanına göre (iki uç dahil). Varsayılan 366, en fazla 1000. |
| `GET` | `/v1/days?device=&from=YYYY-MM-DD&to=YYYY-MM-DD` | Cihaz başına günlük özet (aşağıda); hesabın saat dilimine göre. |
| `GET` | `/v1/export.csv` · `/v1/export.json` | `from`/`to`/`device`/`type` ile dışa aktarma (aşağıda). |
| `GET` `POST` `DELETE` | `/v1/webhooks`, `/v1/webhooks/:id` | Sunucu webhook'ları (en fazla 5; yalnız https). Oluştururken gizli değer bir kez döner. `POST /v1/webhooks/:id/test` ping gönderir. |
| `POST` | `/v1/token/rotate` | Yeni token, eskisi hemen geçersiz. Kullanıcı yenisini uygulamada **Ayarlar → Web erişimi → API anahtarını gir** alanına yapıştırır. |
| `DELETE` | `/v1/account` | Hesabı ve tüm veriyi (örnekler, dakikalar, uyku, skorlar, bantlar, webhook'lar, oturumlar) kalıcı siler. |
| `POST` | `/v1/session` | Web paneli girişi: gövde `{ "token" }`, cevap HttpOnly oturum çerezi. `DELETE` çıkış. |

Ortak parametreler:

- `from`/`to` (`/v1/samples`, `/v1/minutes`, `/v1/sleep`, dışa aktarma): ISO 8601 zaman (`from` dahil, `to` hariç) ya da hesabın saat dilimine göre `YYYY-MM-DD` gün (iki uç dahil). `/v1/scores` ve `/v1/days` yalnız `YYYY-MM-DD` alır.
- `device`: bant kimliği (büyük/küçük harf fark etmez). Verilmezse hesabın bütün bantları.
- Sayfalama (`/v1/minutes`, `/v1/sleep`, `/v1/scores`): cevap `{ "<liste>": [...], "has_more": bool, "next": "…" | null }`. Sonraki sayfa için aynı isteği `after=<next>` ile tekrarla. `next` opaktır; birden çok bant aynı zamanı paylaşsa da satır atlamaz, tekrarlamaz.
- Liste öğeleri gönderim gövdesindeki örnek biçimindedir, artı `device_id`.

### Günlük özet (`/v1/days`)

```json
{ "date": "2026-10-13", "device_id": "5B0E…", "steps": 8421, "calories": 312,
  "heart_rate_min": 52, "heart_rate_max": 131, "heart_rate_avg": 74, "battery_last": 46,
  "sleep_minutes": 419, "nap_minutes": 35,
  "score": { "sleep": 82, "recovery": 64, "strain": 11.4, "rhr": 54, "hrv_rmssd": 41.5,
             "confidence": { "sleep": "high", "recovery": "medium", "strain": "low" }, "algo": "freeband-score/1" } }
```

- `steps`: canlı örneklerin günlük kümülatif en büyüğü ile dakika adımlarının toplamından büyük olanı.
- `calories`: canlı örneklerden. `battery_last`: günün son pil örneği.
- `heart_rate_min/max/avg`: canlı örnekler ve dakikalar; yalnız 30–220 bpm sayılır.
- `sleep_minutes`: o yerel günde **biten** gece uykularının (şekerleme değil) derin + hafif + REM dakikaları. `nap_minutes`: aynı kural, şekerlemeler. Yalnız veri varsa gelir.
- `score`: telefonun o `date` için gönderdiği skor (katkılar `/v1/scores`'ta). Yalnız varsa gelir.
- Herhangi bir kaynakta verisi olan gün listede yer alır; hiç verisi olmayan gün yer almaz. Varsayılan aralık bugün dahil son 14 gün, en fazla 366 gün.

### Dışa aktarma

Sunucununki, tarihî. Telefonunki yukarıda: "Telefondan dışa aktarma".

- `export.json` her türü içerir: `samples` (live, battery), `minutes`, `sleep`, `scores`; öğeler okuma uç noktalarındakiyle aynı. `type` verilirse yalnız o tür dolu gelir.
- `export.csv` düz tablodur, dosya başına bir tablo: varsayılan (ya da `type=live`/`battery`) canlı ve pil örnekleri (`device_id,type,ts,steps,calories,heart_rate,standing_hours,level`); `type=minute`, `type=sleep`, `type=score` o türün kendi sütunlarıyla gelir. `stages` ve `contributors` hücreleri JSON metnidir (RFC 4180'e göre tırnaklı).
- Skorlar dışa aktarmada `ts`'ye göre, uyku `end`'e göre süzülür. Tek seferde toplam en fazla 200 000 satır; fazlası için aralığı böl.

Web sayfaları: `/` (tanıtım ve giriş), `/login#token=...` (uygulamadaki "Web paneli aç" bağlantısı; token URL parçasında kalır, sunucuya gitmez, sayfa onu `POST /v1/session` ile çereze çevirir), `/app` (panel), `/docs` (API belgesi), `/privacy` (gizlilik).

## Güvenlik kuralları

- Token: `fb_` + 32 rastgele baytın base64url'i. D1'de yalnız SHA-256 özeti tutulur.
- Hesaplar birbirinin verisini göremez; her sorgu `account_id` ile sınırlı. Aynı `device.id` iki hesapta iki ayrı banttır.
- Oturum çerezi `HttpOnly; Secure; SameSite=Strict`, 30 gün.
- Gövde boyutu, örnek sayısı, alan aralıkları doğrulanır (ör. `live.heart_rate` 0–250, `level` 0–100, yeni türlerde yukarıdaki aralıklar, `ts` ±2 gün geleceğe kadar); bilinen bir türde tek bir geçersiz alan bütün gövdeyi `400 invalid_body` ile reddeder.
- Webhook hedefi yalnız `https://`, hub'ın kendi alan adına izin yok, 5 sn zaman aşımı.
- Sağlık verisi: kullanıcı "Web erişimi"ni açmadıkça hiçbir şey hub'a gitmez; `DELETE /v1/account` her şeyi siler.
