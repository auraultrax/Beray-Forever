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

## Plus / Mavi Tik başvuruları ve KVKK kaydı

Mevcut Supabase projesinde başvuru, süre ve aydınlatma metni altyapısı için `SUPABASE_LIBERTAG_VERIFICATION_KVKK_DURATION_V1.sql` dosyası saklanır. Bu güncelleme uygulanan projede zaten çalıştırılmıştır.

- Plus açıklaması isteğe bağlıdır; Mavi Tik başvurusunda kategori, doğrulanacak ad, resmî sosyal profil bağlantısı ve açıklama zorunludur. Şirket/kurum başvurularında temsil yetkisini gösteren resmî bağlantı da gerekir.
- Yönetim, başvuruyu onaylarken gün, ay veya yıl cinsinden süre belirler.
- `libertag_application_privacy_notices` tablosunda tek bir aktif Türkçe aydınlatma metni yayımlanır.
- Kullanıcı kutucuğu işaretlediği anda `libertag_application_privacy_acknowledgements` tablosuna metin sürümü, tam metin, SHA-256 özeti ve veritabanı zaman damgası yazılır. Bu, açık rıza kaydı değildir.
- Başvuru ve okuma bildirimi verileri kendi kullanıcı kimliğine bağlıdır; kullanıcı yalnızca kendi kayıtlarını, yönetim tüm kayıtları görebilir.

**Önemli:** Aktif aydınlatma metni henüz yayımlanmadı. Bu nedenle Plus ve Mavi Tik başvuru gönderimi şimdilik güvenlik amacıyla kapalıdır. Veri sorumlusunun gerçek kimliği, iletişim bilgisi, hukuki sebep, saklama süresi ve Supabase Japonya bölgesi için uygun yurt dışı aktarım düzeni hukukçu tarafından netleştirilip `libertag_application_privacy_notices` tablosunda yayımlanmadan başvuru toplama açılmamalıdır.

## Google / Apple OAuth yönlendirmesi

LIBERTAG üretim adresi GitHub Pages'tir:
`https://auraultrax.github.io/Beray-Libertag/`

`index.html` içindeki Google ve Apple OAuth dönüş adresi bu sabit adrese bağlanmıştır. Artık uygulamanın açıldığı sayfanın `location.origin` değeri dönüş adresi olarak kullanılmaz; böylece eski `x-rouge-two.vercel.app` adresine geri dönüş yapılmaz.

Supabase projesinde ayrıca bir defalık şu URL yapılandırması yapılmalıdır:
- Authentication → URL Configuration → Site URL: `https://auraultrax.github.io/Beray-Libertag/`
- Redirect URLs listesine aynı tam adresi ekle: `https://auraultrax.github.io/Beray-Libertag/`
- Eski `x-rouge-two.vercel.app` adresini Site URL olarak kullanma.

Bu panel ayarı GitHub kodundan değiştirilemez. Supabase Auth, `redirectTo` adresini yalnızca Redirect URLs listesinde izin verildiğinde kullanır; izin verilmezse Site URL'ye döner. Bu nedenle panel ayarı tamamlanmadan OAuth dönüşü tamamen doğrulanmış sayılmaz.
