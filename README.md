# LIBERTAG

LIBERTAG, Supabase tabanlı sosyal platform projesidir. Arayüzün ana giriş dosyası `index.html` dosyasıdır.

## Klasörler ve temel dosyalar

- `index.html` — uygulama arayüzü ve istemci davranışları
- `supabase-bridge.js` — mevcut veri katmanı uyumluluğu
- `aurai-widget.js` — BAI arayüzü ve yerel konuşma mantığı
- `sw.js`, `manifest*.json`, `icons/` — PWA ve uygulama simgeleri
- `SUPABASE_TUM_KURULUM.sql` — yeni Supabase projesi için tam veritabanı kurulumu
- `SUPABASE_FOREVER_PLUS_MIGRATION.sql` — mevcut Supabase projesine Plus/yetki güncellemesi
- `supabase/functions/` — Edge Functions
- `FOREVER_TANITIM.txt` — platform ve Plus özelliklerinin tanıtımı

## Kurulum

Supabase SQL, Edge Function Secrets ve Edge Function dağıtım sırası için `BAI-KURULUM.md` dosyasına bak. `service_role` ve model sağlayıcı anahtarlarını istemci dosyalarına ekleme.

Yayınlamadan önce:

```bash
node --check aurai-widget.js
node --test tests/aurai-logic.test.cjs
```

## LIBERTAG Plus özellik geçişi

Mevcut Supabase kurulumunda ek sunucu kurallarını etkinleştirmek için `SUPABASE_FOREVER_PLUS_FEATURES_MIGRATION.sql` dosyasını Supabase SQL Editor'da çalıştırın. Yeni kurulumda `SUPABASE_TUM_KURULUM.sql` bunları içerir. Daha sonra `supabase/functions/aurai-chat` Edge Function'ını yeniden dağıtın.

## Raporlama, başvurular ve Table Editor düzeni

Mevcut Supabase projesine `SUPABASE_LIBERTAG_REPORTS_APPLICATIONS_CLEANUP.sql` bir kez uygulanmıştır. Bu değişiklik:
- Discover ve oda şikâyetlerini kullanıcı kimliğine bağlar; rapor kuyruğunu yalnızca A_UR_A_XX okuyabilir.
- Plus ve Mavi Tik başvurularını `libertag_applications` tablosunda tutar.
- Duyuruları çoklu kayıt olarak yönetir ve yalnızca sistem yöneticisinin yazmasına izin verir.
- Public tablolara açıklamalar ekler; kullanılmadığı doğrulanan boş tabloları silmek yerine `legacy_archive` şemasına taşır.

Yeni bir Supabase projesinde önce temel kurulum dosyalarını çalıştır, ardından bu migration'ı uygula.

Raporların otomatik tekrar kontrolü için kullanıcılar yalnızca kendi rapor kayıtlarını okuyabilir; yönetici tüm raporları görür. Var olan bir projede yalnızca bu RLS düzeltmesi gerekiyorsa `SUPABASE_LIBERTAG_REPORTS_OWNER_SELECT_MIGRATION.sql` dosyasını çalıştır.

## LIBERTAG Plus

Plus paketinde 16 yerleşik uygulama simgesi ve 160 özgün animasyonlu SVG çıkartması bulunur. Keşfet metin-only gönderi, 12 saatlik otomatik Plus gönderi öne çıkarma, emoji animasyonları, Unicode emoji birleştirme, ek oda temaları ve özel baloncuk şekilleri Plus kontrolündedir.
