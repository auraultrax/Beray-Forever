-- LIBERTAG kayıt açık rıza sürüm düzeltmesi + ham IP denetim kaydı
-- Ön koşul: SUPABASE_TUM_KURULUM.sql içindeki consent_versions ve consent_logs tabloları kurulmuş olmalı.
-- Bu ek migration eski v1 onay kayıtlarını değiştirmez veya silmez.

begin;

alter table public.consent_logs
  add column if not exists client_ip inet;

alter table public.consent_logs
  add column if not exists client_ip_source text;

create or replace function public.aurax_capture_consent_client_ip()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_headers jsonb := '{}'::jsonb;
  v_ip_text text;
  v_source text;
begin
  -- IP, tarayıcının gönderdiği bir form alanından değil,
  -- Supabase/PostgREST isteğinin sunucu tarafındaki header bağlamından alınır.
  begin
    v_headers := coalesce(
      nullif(current_setting('request.headers', true), '')::jsonb,
      '{}'::jsonb
    );
  exception when others then
    v_headers := '{}'::jsonb;
  end;

  -- Cloudflare üzerinden gelen gerçek ziyaretçi IP'si için öncelikli başlık.
  v_ip_text := nullif(btrim(v_headers ->> 'cf-connecting-ip'), '');
  if v_ip_text is not null then
    v_source := 'cf-connecting-ip';
  end if;

  -- Proxy zinciri için Supabase/PostgREST'in belgelediği yedek başlık.
  if v_ip_text is null then
    v_ip_text := nullif(
      btrim(split_part(coalesce(v_headers ->> 'x-forwarded-for', ''), ',', 1)),
      ''
    );
    if v_ip_text is not null then
      v_source := 'x-forwarded-for';
    end if;
  end if;

  if v_ip_text is null then
    v_ip_text := nullif(btrim(v_headers ->> 'x-real-ip'), '');
    if v_ip_text is not null then
      v_source := 'x-real-ip';
    end if;
  end if;

  if v_ip_text is not null then
    begin
      new.client_ip := v_ip_text::inet;
      new.client_ip_source := v_source;
    exception when invalid_text_representation then
      new.client_ip := null;
      new.client_ip_source := null;
    end;
  else
    new.client_ip := null;
    new.client_ip_source := null;
  end if;

  return new;
end;
$function$;

revoke all on function public.aurax_capture_consent_client_ip()
  from public, anon, authenticated;

drop trigger if exists consent_logs_capture_client_ip
  on public.consent_logs;

create trigger consent_logs_capture_client_ip
before insert on public.consent_logs
for each row
execute function public.aurax_capture_consent_client_ip();

comment on column public.consent_logs.client_ip is
  'Ham istemci IP adresi. Supabase/PostgREST istek başlıklarından sunucu tarafında alınır; mevcut consent_logs yönetici RLS politikasıyla korunur.';

comment on column public.consent_logs.client_ip_source is
  'IP adresinin alındığı sunucu istek başlığı (cf-connecting-ip, x-forwarded-for veya x-real-ip).';

-- İmmutable v1 satırına dokunmuyoruz; eşleşen yeni v2 sürümü ekleniyor.
insert into public.consent_versions (version, consent_text)
values ('aurax-acik-riza-v2', $kvkk_v2$AÇIK RIZA METNİ
LIBERTAG hesabınızı oluşturmak için aşağıda belirtilen kişisel verilerinizin işlenmesine ilişkin açık rızanız alınmaktadır.

1) İşlenecek veriler: Ad, soyad, kullanıcı adı, doğum tarihi ve bölge bilgisi; kayıt için seçtiğiniz Google veya Apple hesabınızın e-posta adresi ve hesap kimliği. Şifreniz düz metin olarak saklanmaz. IP adresiniz ham biçimde, cihaz bilgilerinizin güvenlik amaçlı özeti (hash) kaydedilir.
2) Amaçlar: Hesabınızı oluşturmak ve doğrulamak; giriş yapmak; şifre sıfırlama ve şifre değiştirme işlemlerini bu Google/Apple hesabınız üzerinden yürütmek; 15 yaş alt sınırını kontrol etmek; hesap güvenliğini sağlamak; kötüye kullanım ve şikayetleri incelemek; yasal yükümlülüklere uymak.
3) Aktarım: Veriler, kimlik doğrulama ve barındırma hizmeti sağlayıcıları (ör. Google, Apple) aracılığıyla işlenebilir. Mevzuata uygun resmî talep hâlinde gerekli veriler yetkili kamu kurum ve kuruluşlarıyla paylaşılabilir.
4) Saklama: Verileriniz hesabınız açık olduğu sürece ve ilgili mevzuatın öngördüğü süreler boyunca saklanır. Hesap silme talebiniz, yasal saklama yükümlülükleri saklı kalmak kaydıyla işleme alınır.
5) Haklarınız: KVKK'nın 11. maddesi kapsamında verilerinizin işlenip işlenmediğini öğrenme, düzeltilmesini ve silinmesini isteme, işlenmesine itiraz etme haklarına sahipsiniz.
6) Onay kaydı: Bu onayınız; onaylanan metnin sürüm bilgisi ve özeti, onay tarihi ve saati (saniyeye kadar), hesap kimliğiniz, ham IP adresiniz ve güvenlik amaçlı cihaz özeti birlikte kayıt altına alınır.
7) Rıza ve hesap zorunluluğu: Açık rızayı vermezseniz ve bir Google veya Apple hesabı bağlamazsanız hesap oluşturulamaz. Onayınızı dilediğiniz zaman geri çekebilirsiniz; geri çekme hesabınızın kapatılmasına yol açabilir.
8) Yaş beyanı: 15 yaşını doldurmuş olduğunuzu beyan edersiniz.$kvkk_v2$)
on conflict (version) do nothing;

notify pgrst, 'reload schema';

commit;
