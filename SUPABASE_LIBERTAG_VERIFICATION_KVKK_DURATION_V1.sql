-- LIBERTAG Plus / Mavi Tik / KVKK başvuru altyapısı
-- Hedef proje: zblbsjmtituericpmazj
-- Bu dosya, mevcut public.libertag_applications tablosuna ekleme yapar.
-- Aktif KVKK metni bu dosyaya yazılmaz; gerçek veri sorumlusu bilgileriyle
-- hukukçu tarafından kontrol edildikten sonra Table Editor'da yayımlanmalıdır.
-- Uygulama, aktif ve geçerli bir metin bulunana kadar başvuru almaz.

BEGIN;

-- 1) Başvuru ve doğrulama bilgileri
ALTER TABLE public.libertag_applications
  ADD COLUMN IF NOT EXISTS verification_name text,
  ADD COLUMN IF NOT EXISTS verification_category text,
  ADD COLUMN IF NOT EXISTS official_website_url text,
  ADD COLUMN IF NOT EXISTS official_social_url text,
  ADD COLUMN IF NOT EXISTS institution_authorization_url text,
  ADD COLUMN IF NOT EXISTS kvkk_notice_acknowledged boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS kvkk_notice_version text,
  ADD COLUMN IF NOT EXISTS kvkk_notice_text text,
  ADD COLUMN IF NOT EXISTS kvkk_notice_hash text,
  ADD COLUMN IF NOT EXISTS kvkk_notice_acknowledged_at timestamptz,
  ADD COLUMN IF NOT EXISTS granted_duration_value integer,
  ADD COLUMN IF NOT EXISTS granted_duration_unit text,
  ADD COLUMN IF NOT EXISTS granted_until timestamptz,
  ADD COLUMN IF NOT EXISTS privacy_acknowledgement_id uuid;

ALTER TABLE public.libertag_applications
  ALTER COLUMN reason SET DEFAULT '';

ALTER TABLE public.libertag_applications
  DROP CONSTRAINT IF EXISTS libertag_applications_reason_check;

ALTER TABLE public.libertag_applications
  ADD CONSTRAINT libertag_applications_reason_check
  CHECK (
    (application_type = 'plus'
      AND char_length(btrim(coalesce(reason, ''))) <= 1000)
    OR
    (application_type = 'verified'
      AND char_length(btrim(coalesce(reason, ''))) BETWEEN 30 AND 1000)
  ) NOT VALID;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'libertag_applications_verification_fields_check'
      AND conrelid = 'public.libertag_applications'::regclass
  ) THEN
    ALTER TABLE public.libertag_applications
      ADD CONSTRAINT libertag_applications_verification_fields_check
      CHECK (
        application_type <> 'verified'
        OR (
          nullif(btrim(verification_name), '') IS NOT NULL
          AND verification_category IN (
            'content_creator','public_figure','artist_athlete','company_brand','institution'
          )
          AND official_social_url ~* '^https://'
          AND (
            verification_category NOT IN ('company_brand','institution')
            OR institution_authorization_url ~* '^https://'
          )
          AND (official_website_url IS NULL OR official_website_url ~* '^https://')
        )
      ) NOT VALID;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'libertag_applications_kvkk_evidence_check'
      AND conrelid = 'public.libertag_applications'::regclass
  ) THEN
    ALTER TABLE public.libertag_applications
      ADD CONSTRAINT libertag_applications_kvkk_evidence_check
      CHECK (
        kvkk_notice_acknowledged IS FALSE
        OR (
          nullif(btrim(kvkk_notice_version), '') IS NOT NULL
          AND nullif(btrim(kvkk_notice_text), '') IS NOT NULL
          AND kvkk_notice_hash ~ '^[0-9a-f]{64}$'
        )
      ) NOT VALID;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'libertag_applications_granted_duration_check'
      AND conrelid = 'public.libertag_applications'::regclass
  ) THEN
    ALTER TABLE public.libertag_applications
      ADD CONSTRAINT libertag_applications_granted_duration_check
      CHECK (
        (granted_duration_value IS NULL AND granted_duration_unit IS NULL)
        OR (
          granted_duration_value > 0
          AND granted_duration_unit IN ('days','months','years')
        )
      ) NOT VALID;
  END IF;

-- Başvuru-okuma bildirimi dış anahtarı onay tablosu oluşturulduktan sonra eklenir.
END;
$$;

-- 2) Yayımlanmış KVKK aydınlatma metinleri
CREATE TABLE IF NOT EXISTS public.libertag_application_privacy_notices (
  version text PRIMARY KEY,
  notice_text text NOT NULL,
  is_active boolean NOT NULL DEFAULT false,
  published_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  published_by text,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT libertag_application_privacy_notice_version_check
    CHECK (char_length(btrim(version)) BETWEEN 3 AND 120),
  CONSTRAINT libertag_application_privacy_notice_text_check
    CHECK (
      char_length(btrim(notice_text)) BETWEEN 500 AND 20000
      AND position('[' in notice_text) = 0
      AND position(']' in notice_text) = 0
    )
);

CREATE UNIQUE INDEX IF NOT EXISTS libertag_application_privacy_one_active_idx
  ON public.libertag_application_privacy_notices (is_active)
  WHERE is_active IS TRUE;

ALTER TABLE public.libertag_application_privacy_notices ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.libertag_application_privacy_notices TO authenticated;

DROP POLICY IF EXISTS libertag_application_privacy_notice_select_active_admin
  ON public.libertag_application_privacy_notices;
CREATE POLICY libertag_application_privacy_notice_select_active_admin
ON public.libertag_application_privacy_notices
FOR SELECT TO authenticated
USING (is_active IS TRUE OR public.aurax_base_is_admin((select auth.uid())));

DROP POLICY IF EXISTS libertag_application_privacy_notice_insert_admin
  ON public.libertag_application_privacy_notices;
CREATE POLICY libertag_application_privacy_notice_insert_admin
ON public.libertag_application_privacy_notices
FOR INSERT TO authenticated
WITH CHECK (public.aurax_base_is_admin((select auth.uid())));

DROP POLICY IF EXISTS libertag_application_privacy_notice_update_admin
  ON public.libertag_application_privacy_notices;
CREATE POLICY libertag_application_privacy_notice_update_admin
ON public.libertag_application_privacy_notices
FOR UPDATE TO authenticated
USING (public.aurax_base_is_admin((select auth.uid())))
WITH CHECK (public.aurax_base_is_admin((select auth.uid())));

DROP POLICY IF EXISTS libertag_application_privacy_notice_delete_admin
  ON public.libertag_application_privacy_notices;
CREATE POLICY libertag_application_privacy_notice_delete_admin
ON public.libertag_application_privacy_notices
FOR DELETE TO authenticated
USING (public.aurax_base_is_admin((select auth.uid())));

-- 3) Kutucuk işaretlendiği anda oluşturulan ayrı okuma bildirimi
CREATE TABLE IF NOT EXISTS public.libertag_application_privacy_acknowledgements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  auth_uid uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  username text NOT NULL,
  application_type text NOT NULL CHECK (application_type IN ('plus','verified')),
  notice_version text NOT NULL,
  notice_text text NOT NULL,
  notice_hash text NOT NULL CHECK (notice_hash ~ '^[0-9a-f]{64}$'),
  acknowledged_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT libertag_application_privacy_ack_notice_text_check
    CHECK (
      char_length(btrim(notice_text)) BETWEEN 500 AND 20000
      AND position('[' in notice_text) = 0
      AND position(']' in notice_text) = 0
    )
);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'libertag_applications_privacy_acknowledgement_fkey'
      AND conrelid = 'public.libertag_applications'::regclass
  ) THEN
    ALTER TABLE public.libertag_applications
      ADD CONSTRAINT libertag_applications_privacy_acknowledgement_fkey
      FOREIGN KEY (privacy_acknowledgement_id)
      REFERENCES public.libertag_application_privacy_acknowledgements(id);
  END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS libertag_application_privacy_ack_uid_created_idx
  ON public.libertag_application_privacy_acknowledgements (auth_uid, acknowledged_at DESC);

CREATE UNIQUE INDEX IF NOT EXISTS libertag_applications_privacy_acknowledgement_uidx
  ON public.libertag_applications (privacy_acknowledgement_id)
  WHERE privacy_acknowledgement_id IS NOT NULL;

ALTER TABLE public.libertag_application_privacy_acknowledgements ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT
  ON public.libertag_application_privacy_acknowledgements TO authenticated;

DROP POLICY IF EXISTS libertag_application_privacy_ack_select_own_admin
  ON public.libertag_application_privacy_acknowledgements;
CREATE POLICY libertag_application_privacy_ack_select_own_admin
ON public.libertag_application_privacy_acknowledgements
FOR SELECT TO authenticated
USING (
  auth_uid = (select auth.uid())
  OR public.aurax_base_is_admin((select auth.uid()))
);

DROP POLICY IF EXISTS libertag_application_privacy_ack_insert_self
  ON public.libertag_application_privacy_acknowledgements;
CREATE POLICY libertag_application_privacy_ack_insert_self
ON public.libertag_application_privacy_acknowledgements
FOR INSERT TO authenticated
WITH CHECK (
  auth_uid = (select auth.uid())
  AND username = public.aurax_base_current_username((select auth.uid()))
  AND EXISTS (
    SELECT 1
    FROM public.libertag_application_privacy_notices n
    WHERE n.is_active IS TRUE
      AND n.version = notice_version
      AND n.notice_text = notice_text
  )
  AND notice_hash = encode(extensions.digest(notice_text, 'sha256'), 'hex')
);

-- 4) Sunucu tarafında zaman damgası oluştur
COMMENT ON COLUMN public.libertag_application_privacy_acknowledgements.auth_uid IS
'Onay bildirimini veren kullanıcının Supabase Auth kimliği.';
COMMENT ON COLUMN public.libertag_application_privacy_acknowledgements.username IS
'Onay bildirimini veren LIBERTAG kullanıcı adı.';
COMMENT ON COLUMN public.libertag_application_privacy_acknowledgements.application_type IS
'Onay ekranının ait olduğu başvuru türü: Plus veya Mavi Tik.';
COMMENT ON COLUMN public.libertag_application_privacy_acknowledgements.notice_version IS
'Kullanıcıya gösterilen aktif aydınlatma metni sürümü.';
COMMENT ON COLUMN public.libertag_application_privacy_acknowledgements.notice_text IS
'Kutucuk işaretlendiği anda gösterilen aydınlatma metninin tam kopyası.';
COMMENT ON COLUMN public.libertag_application_privacy_acknowledgements.notice_hash IS
'Metnin SHA-256 özeti; veritabanında yayımlanmış sürümle eşleşmesi denetlenir.';
COMMENT ON COLUMN public.libertag_application_privacy_acknowledgements.acknowledged_at IS
'Kutucuk işaretlendiğinde veritabanı tarafından kaydedilen tarih ve saat.';

CREATE OR REPLACE FUNCTION public.libertag_stamp_application_notice()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF TG_OP = 'INSERT'
     AND NEW.kvkk_notice_acknowledged IS TRUE
     AND NEW.kvkk_notice_acknowledged_at IS NULL THEN
    NEW.kvkk_notice_acknowledged_at := clock_timestamp();
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS libertag_stamp_application_notice_trigger
  ON public.libertag_applications;
CREATE TRIGGER libertag_stamp_application_notice_trigger
BEFORE INSERT ON public.libertag_applications
FOR EACH ROW EXECUTE FUNCTION public.libertag_stamp_application_notice();

CREATE OR REPLACE FUNCTION public.libertag_stamp_privacy_acknowledgement()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  NEW.acknowledged_at := clock_timestamp();
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS libertag_stamp_privacy_acknowledgement_trigger
  ON public.libertag_application_privacy_acknowledgements;
CREATE TRIGGER libertag_stamp_privacy_acknowledgement_trigger
BEFORE INSERT ON public.libertag_application_privacy_acknowledgements
FOR EACH ROW EXECUTE FUNCTION public.libertag_stamp_privacy_acknowledgement();

-- 5) Başvuru sahibinin yalnızca kendi aktif metin onayını kullanmasına izin ver
DROP POLICY IF EXISTS libertag_applications_insert_self
  ON public.libertag_applications;
CREATE POLICY libertag_applications_insert_self
ON public.libertag_applications
FOR INSERT TO authenticated
WITH CHECK (
  auth_uid = (select auth.uid())
  AND username = public.aurax_base_current_username((select auth.uid()))
  AND status = 'pending'
  AND reviewed_at IS NULL
  AND reviewed_by IS NULL
  AND kvkk_notice_acknowledged IS TRUE
  AND kvkk_notice_acknowledged_at IS NOT NULL
  AND nullif(btrim(kvkk_notice_version), '') IS NOT NULL
  AND nullif(btrim(kvkk_notice_text), '') IS NOT NULL
  AND position('[' in kvkk_notice_text) = 0
  AND position(']' in kvkk_notice_text) = 0
  AND kvkk_notice_hash = encode(extensions.digest(kvkk_notice_text, 'sha256'), 'hex')
  AND EXISTS (
    SELECT 1
    FROM public.libertag_application_privacy_notices n
    WHERE n.is_active IS TRUE
      AND n.version = libertag_applications.kvkk_notice_version
      AND n.notice_text = libertag_applications.kvkk_notice_text
  )
  AND privacy_acknowledgement_id IS NOT NULL
  AND EXISTS (
    SELECT 1
    FROM public.libertag_application_privacy_acknowledgements a
    WHERE a.id = libertag_applications.privacy_acknowledgement_id
      AND a.auth_uid = libertag_applications.auth_uid
      AND a.username = libertag_applications.username
      AND a.application_type = libertag_applications.application_type
      AND a.notice_version = libertag_applications.kvkk_notice_version
      AND a.notice_text = libertag_applications.kvkk_notice_text
      AND a.notice_hash = libertag_applications.kvkk_notice_hash
  )
  AND (
    application_type = 'plus'
    OR (
      application_type = 'verified'
      AND nullif(btrim(verification_name), '') IS NOT NULL
      AND verification_category IN (
        'content_creator','public_figure','artist_athlete','company_brand','institution'
      )
      AND official_social_url ~* '^https://'
      AND char_length(btrim(coalesce(reason, ''))) BETWEEN 30 AND 1000
      AND (
        verification_category NOT IN ('company_brand','institution')
        OR institution_authorization_url ~* '^https://'
      )
      AND (official_website_url IS NULL OR official_website_url ~* '^https://')
    )
  )
);

-- 6) Plus süreleri: gün / ay / yıl
CREATE OR REPLACE FUNCTION public.aurax_admin_set_plus_member(
  p_username text,
  p_enabled boolean,
  p_duration_value integer,
  p_duration_unit text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_requested text := btrim(coalesce(p_username, ''));
  v_user_id text;
  v_user_data jsonb;
  v_actor text;
  v_unit text := lower(btrim(coalesce(p_duration_unit, 'days')));
  v_duration integer := coalesce(p_duration_value, 7);
  v_now timestamptz := clock_timestamp();
  v_now_ms bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
  v_plus_until_ms bigint;
BEGIN
  IF auth.uid() IS NULL
     OR NOT public.aurax_base_is_admin(auth.uid())
     OR public.aurax_base_current_username(auth.uid()) IS DISTINCT FROM 'A_UR_A_XX' THEN
    RAISE EXCEPTION 'Only A_UR_A_XX can manage LIBERTAG Plus membership.' USING errcode = '42501';
  END IF;

  IF v_requested = '' OR length(v_requested) > 40 THEN
    RAISE EXCEPTION 'Geçerli bir kullanıcı adı girin.' USING errcode = '22023';
  END IF;
  IF lower(v_requested) = lower('A_UR_A_XX') THEN
    RAISE EXCEPTION 'Yönetici hesabına Plus üyeliği atanamaz.' USING errcode = '22023';
  END IF;

  IF coalesce(p_enabled, false) THEN
    IF v_unit = 'days' AND v_duration BETWEEN 1 AND 365 THEN
      v_plus_until_ms := v_now_ms + (v_duration::bigint * 86400000);
    ELSIF v_unit = 'months' AND v_duration BETWEEN 1 AND 120 THEN
      v_plus_until_ms := (extract(epoch from (v_now + make_interval(months => v_duration))) * 1000)::bigint;
    ELSIF v_unit = 'years' AND v_duration BETWEEN 1 AND 10 THEN
      v_plus_until_ms := (extract(epoch from (v_now + make_interval(years => v_duration))) * 1000)::bigint;
    ELSE
      RAISE EXCEPTION 'Plus süresi: 1-365 gün, 1-120 ay veya 1-10 yıl olmalıdır.' USING errcode = '22023';
    END IF;
  ELSE
    v_plus_until_ms := NULL;
  END IF;

  SELECT u.id, u.data
    INTO v_user_id, v_user_data
  FROM public.users u
  WHERE lower(u.id) = lower(v_requested)
     OR lower(coalesce(u.data ->> 'username', '')) = lower(v_requested)
  ORDER BY CASE WHEN lower(u.id) = lower(v_requested) THEN 0 ELSE 1 END
  LIMIT 1
  FOR UPDATE;

  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Bu kullanıcı adıyla eşleşen üye bulunamadı.' USING errcode = 'P0002';
  END IF;

  v_actor := coalesce(public.aurax_base_current_username(auth.uid()), 'A_UR_A_XX');

  UPDATE public.users
  SET data = coalesce(data, '{}'::jsonb) || jsonb_build_object(
    'plusMember', coalesce(p_enabled, false),
    'plusGrantedAt', CASE WHEN coalesce(p_enabled, false) THEN v_now_ms ELSE NULL END,
    'plusGrantedBy', CASE WHEN coalesce(p_enabled, false) THEN v_actor ELSE NULL END,
    'plusUntil', v_plus_until_ms
  )
  WHERE id = v_user_id;

  RETURN jsonb_build_object(
    'ok', true,
    'userId', v_user_id,
    'username', coalesce(v_user_data ->> 'username', v_user_id),
    'plusMember', coalesce(p_enabled, false),
    'plusUntil', v_plus_until_ms
  );
END;
$function$;

-- Table Editor'da okunabilir Türkçe açıklamalar
COMMENT ON TABLE public.libertag_applications IS
'LIBERTAG Plus ve Mavi Tik başvuruları. Doğrulama kanıtları, süre ve KVKK metin sürümü kaydı burada tutulur.';

COMMENT ON TABLE public.libertag_application_privacy_notices IS
'Yayımlanmış KVKK aydınlatma metinleri. Kullanıcılar yalnızca aktif metni okur; yayımlama yetkisi yönetimdedir.';

COMMENT ON TABLE public.libertag_application_privacy_acknowledgements IS
'KVKK Aydınlatma Metni okudum kutusu işaretlendiğinde anında yazılan kayıt. Açık rıza değildir.';

COMMENT ON COLUMN public.libertag_applications.verification_name IS
'Doğrulanması istenen kişi, marka veya kurumun kamuya açık bilinen adı.';

COMMENT ON COLUMN public.libertag_applications.verification_category IS
'Başvuru kategorisi: içerik üreticisi, kamuya açık kişi, sanatçı/sporcu, şirket/marka veya kurum/kuruluş.';

COMMENT ON COLUMN public.libertag_applications.official_website_url IS
'Doğrulama incelemesinde kullanılacak resmî internet sitesi bağlantısı; isteğe bağlıdır.';

COMMENT ON COLUMN public.libertag_applications.official_social_url IS
'Doğrulanması istenen hesapla ilişkili herkese açık resmî sosyal profil bağlantısı.';

COMMENT ON COLUMN public.libertag_applications.institution_authorization_url IS
'Şirket veya kurum adına başvurularda temsil yetkisini gösteren resmî bağlantı.';

COMMENT ON COLUMN public.libertag_applications.kvkk_notice_acknowledged IS
'Başvuru sahibinin aydınlatma metnini okuduğunu bildirdiğini gösterir; açık rıza değildir.';

COMMENT ON COLUMN public.libertag_applications.kvkk_notice_version IS
'Başvuru sırasında okunan Türkçe aydınlatma metninin sürümü.';

COMMENT ON COLUMN public.libertag_applications.kvkk_notice_text IS
'Başvuru sırasında kullanıcıya gösterilen aydınlatma metninin tam kopyası.';

COMMENT ON COLUMN public.libertag_applications.kvkk_notice_hash IS
'Aydınlatma metninin SHA-256 özeti.';

COMMENT ON COLUMN public.libertag_applications.kvkk_notice_acknowledged_at IS
'Başvuru kaydında aydınlatma metni okuma bildiriminin veritabanı zamanı.';

COMMENT ON COLUMN public.libertag_applications.privacy_acknowledgement_id IS
'Kutucuk işaretlendiğinde anında oluşturulan ayrı okuma bildirimi kaydının kimliği.';

COMMENT ON COLUMN public.libertag_applications.granted_duration_value IS
'Yönetim tarafından onaylanan Plus veya Mavi Tik süresinin sayısal değeri.';

COMMENT ON COLUMN public.libertag_applications.granted_duration_unit IS
'Yönetim tarafından onaylanan sürenin birimi: days, months veya years.';

COMMENT ON COLUMN public.libertag_applications.granted_until IS
'Başvuruyla verilen Plus veya Mavi Tik yetkisinin bitiş zamanı.';

COMMIT;

-- NOT:
-- Aktif metin eklenmeden/is_active=true yapılmadan kullanıcılar başvuru gönderemez.
-- Gerçek veri sorumlusu, hukuki sebep, saklama süresi ve yurt dışı aktarım güvenceleri
-- doğru bilgilerle doldurulmalı ve hukukçu tarafından kontrol edilmelidir.
