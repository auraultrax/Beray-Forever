-- LIBERTAG: user reports, membership applications, announcement moderation, table documentation and archive
-- Applied to Supabase project zblbsjmtituericpmazj as migration 20261204184938.
-- This file is kept in the repository so the live schema change is reviewable.
-- It is safe to re-run; archive moves are guarded by to_regclass checks.

begin;

-- Reports: authenticated users can submit their own report; only the system admin can review reports.
alter table public.reports enable row level security;
drop policy if exists aurax_reports_select_auth on public.reports;
drop policy if exists aurax_reports_insert_owner on public.reports;
drop policy if exists aurax_reports_update_owner on public.reports;
drop policy if exists aurax_reports_delete_owner on public.reports;
drop policy if exists aurax_reports_select_admin on public.reports;
drop policy if exists aurax_reports_select_owner_or_admin on public.reports;
drop policy if exists aurax_reports_insert_authenticated_owner on public.reports;
drop policy if exists aurax_reports_update_admin on public.reports;
drop policy if exists aurax_reports_delete_admin on public.reports;

create policy aurax_reports_select_owner_or_admin
on public.reports for select to authenticated
using (
  coalesce(data ->> 'authUid','') = auth.uid()::text
  or public.aurax_base_is_admin(auth.uid())
);

create policy aurax_reports_insert_authenticated_owner
on public.reports for insert to authenticated
with check (
  coalesce(data ->> 'authUid','') = auth.uid()::text
  and coalesce(data ->> 'reporter','') = public.aurax_base_current_username(auth.uid())
  and coalesce(data ->> 'reportedUser','') <> ''
);

create policy aurax_reports_update_admin
on public.reports for update to authenticated
using (public.aurax_base_is_admin(auth.uid()))
with check (public.aurax_base_is_admin(auth.uid()));

create policy aurax_reports_delete_admin
on public.reports for delete to authenticated
using (public.aurax_base_is_admin(auth.uid()));

comment on table public.reports is 'Kullanıcı şikâyetleri ve otomatik güvenlik incelemeleri. Şikâyet gönderen kendi kaydını oluşturabilir; kayıtları yalnızca sistem yöneticisi okuyup sonuçlandırır.';

-- Announcements already support multiple rows. Restrict all changes to the actual system admin.
alter table public.announcements enable row level security;
drop policy if exists aurax_announcements_select_auth on public.announcements;
drop policy if exists aurax_announcements_insert_owner on public.announcements;
drop policy if exists aurax_announcements_update_owner on public.announcements;
drop policy if exists aurax_announcements_delete_owner on public.announcements;
drop policy if exists aurax_announcements_select_authenticated on public.announcements;
drop policy if exists aurax_announcements_insert_admin on public.announcements;
drop policy if exists aurax_announcements_update_admin on public.announcements;
drop policy if exists aurax_announcements_delete_admin on public.announcements;

create policy aurax_announcements_select_authenticated
on public.announcements for select to authenticated
using (true);

create policy aurax_announcements_insert_admin
on public.announcements for insert to authenticated
with check (public.aurax_base_is_admin(auth.uid()));

create policy aurax_announcements_update_admin
on public.announcements for update to authenticated
using (public.aurax_base_is_admin(auth.uid()))
with check (public.aurax_base_is_admin(auth.uid()));

create policy aurax_announcements_delete_admin
on public.announcements for delete to authenticated
using (public.aurax_base_is_admin(auth.uid()));

comment on table public.announcements is 'A_UR_A_XX tarafından yayımlanan duyurular. Her duyuru ayrı satırdır; aynı anda birden fazla duyuru saklanabilir.';

-- In-app Plus and blue verification application inbox.
create table if not exists public.libertag_applications (
  id uuid primary key default gen_random_uuid(),
  auth_uid uuid not null references auth.users(id) on delete cascade,
  username text not null,
  application_type text not null check (application_type in ('plus','verified')),
  reason text not null check (char_length(btrim(reason)) between 30 and 1000),
  reference_url text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default clock_timestamp(),
  reviewed_at timestamptz,
  reviewed_by text
);

create unique index if not exists libertag_applications_one_pending_per_type
on public.libertag_applications(auth_uid, application_type)
where status = 'pending';

create index if not exists libertag_applications_pending_created_idx
on public.libertag_applications(status, created_at);

alter table public.libertag_applications enable row level security;
revoke all on table public.libertag_applications from public, anon;
grant select, insert, update, delete on table public.libertag_applications to authenticated;

drop policy if exists libertag_applications_select_own_admin on public.libertag_applications;
drop policy if exists libertag_applications_insert_self on public.libertag_applications;
drop policy if exists libertag_applications_update_admin on public.libertag_applications;
drop policy if exists libertag_applications_delete_admin on public.libertag_applications;

create policy libertag_applications_select_own_admin
on public.libertag_applications for select to authenticated
using (auth_uid = auth.uid() or public.aurax_base_is_admin(auth.uid()));

create policy libertag_applications_insert_self
on public.libertag_applications for insert to authenticated
with check (
  auth_uid = auth.uid()
  and username = public.aurax_base_current_username(auth.uid())
  and status = 'pending'
  and reviewed_at is null
  and reviewed_by is null
);

create policy libertag_applications_update_admin
on public.libertag_applications for update to authenticated
using (public.aurax_base_is_admin(auth.uid()))
with check (public.aurax_base_is_admin(auth.uid()));

create policy libertag_applications_delete_admin
on public.libertag_applications for delete to authenticated
using (public.aurax_base_is_admin(auth.uid()));

comment on table public.libertag_applications is 'Kullanıcıların uygulama içinden gönderdiği Plus ve Mavi Tik başvuruları. Başvuru sahibi kendi kaydını görebilir; yönetim inceleyip onaylar veya reddeder.';

-- Explain public tables in Supabase Table Editor.
comment on table public.users is 'Libertag kullanıcı profilleri ve hesap durumu. Kimlik, e-posta ve KVKK bağlantı alanları özel tutulur.';
comment on table public.account_links is 'Supabase Auth kullanıcı kimliği ile Libertag kullanıcı adını eşler.';
comment on table public.posts is 'Keşfet akışındaki gönderiler; metin, medya, beğeni ve yorum verilerini içerir.';
comment on table public.rooms is 'Sohbet odaları, oda üyeleri, yöneticileri ve oda ayarları.';
comment on table public.statuses is '24 saatlik durum/hikâye paylaşımları.';
comment on table public.notifications is 'Kullanıcı bildirimleri ve okundu durumları.';
comment on table public.votes is 'Liderlik/oylama özelliklerinin kullanıcı oy kayıtları.';
comment on table public.restrictions is 'Kullanıcılara uygulanan süreli veya süresiz erişim kısıtlamaları.';
comment on table public.banned_users is 'Sistem genelinde engellenen kullanıcı adları.';
comment on table public.banned_ips is 'Kötüye kullanım nedeniyle engellenen IP özetleri/değerleri.';
comment on table public.banned_devices is 'Sistem genelinde engellenen cihaz kayıtları.';
comment on table public.banned_emails is 'Sistem genelinde engellenen e-posta kayıtları.';
comment on table public.push_tokens is 'Web Push abonelikleri; özel VAPID anahtarları bu tabloda tutulmaz.';
comment on table public.ad_impressions is 'Reklam gösterim sayacı/analitik kayıtları.';
comment on table public.room_messages is 'Oda mesajları için yapılandırılmış mesaj kayıtları.';
comment on table public.comments is 'Gönderi yorumları için yardımcı ilişkisel kayıt tablosu.';
comment on table public.likes is 'Gönderi, yorum ve durum beğenileri için yardımcı ilişkisel kayıt tablosu.';
comment on table public.messages is 'Oda mesajı/reaksiyon korumalarıyla ilişkili yardımcı mesaj tablosu.';
comment on table public.reactions is 'Oda mesajlarına verilen emoji tepkileri.';
comment on table public.consent_versions is 'Kullanıcıya gösterilen KVKK/açık rıza metni sürümleri ve SHA-256 özetleri.';
comment on table public.consent_logs is 'Kullanıcıların açık rıza onayları; zaman ve sürüm kaydı değiştirilemez.';
comment on table public.aurai_usage_daily is 'BAI/AuraI günlük istek sayaçları; sohbet içeriği tutmaz.';
comment on table public.education_records is 'Beray Eğitim içerik ve ders kayıtları. Mevcut kayıtlara dokunulmaz.';
comment on table public.education_test_answer_keys is 'Beray Eğitim sınav/deneme cevap anahtarları. Mevcut kayıtlar korunur.';
comment on table public.beray_admins is 'Beray Eğitim/portal yönetim yetkileri.';
comment on table public.beray_submissions is 'Beray portalına gönderilen içerik ve talepler.';
comment on table public.beray_revisions is 'Beray portalı içerik revizyon geçmişi.';
comment on table public.beray_publications is 'Beray portalında yayımlanan içerik ve yayın metaverisi.';
comment on table public.beray_messages is 'Beray portalı kullanıcı/yönetim mesaj kayıtları.';
comment on table public.beray_mail is 'Beray portalı e-posta gönderim/kuyruk kayıtları.';
comment on table public.beray_ai_usage_daily is 'Beray AI günlük kullanım sayaçları.';
comment on table public.forever_plus_members is 'Eski/uyumluluk amaçlı Plus üyelik tablosu. İlgili RPC fonksiyonları bulunduğu için korunur.';
comment on table public.fe_schools is 'Forever Eğitim okul kayıtları.';
comment on table public.fe_members is 'Forever Eğitim öğrenci, öğretmen ve yönetici üyelik eşlemeleri.';
comment on table public.fe_verified_emails is 'Forever Eğitim kurum e-posta doğrulama kayıtları.';
comment on table public.fe_classes is 'Forever Eğitim sınıfları.';
comment on table public.fe_class_teachers is 'Forever Eğitim sınıf-öğretmen ilişkileri.';
comment on table public.fe_class_students is 'Forever Eğitim sınıf-öğrenci ilişkileri.';
comment on table public.fe_posts is 'Forever Eğitim sınıf/okul gönderileri.';
comment on table public.fe_points_log is 'Forever Eğitim puan hareket geçmişi.';
comment on table public.fe_board_state is 'Forever Eğitim ortak tahta durumları.';
comment on table public.fe_board_strokes is 'Forever Eğitim ortak tahta çizim hareketleri.';
comment on table public.fe_board_messages is 'Forever Eğitim ortak tahta sohbet mesajları.';
comment on table public.plus_referral_campaign_views is 'Plus davet kampanyası gösterim kayıtları.';
comment on table public.plus_referral_codes is 'Kullanıcıların Plus davet kodları.';
comment on table public.plus_referral_redemptions is 'Kullanılmış Plus davet kodları ve ödül kayıtları.';
comment on table public.plus_referral_attempts is 'Davet kodu deneme hız sınırı sayaçları.';
comment on table public.account_deletion_audit is 'Kişisel kimlik bilgisi tutmayan hesap silme denetim kayıtları ve saklama son tarihi.';
comment on table public.aurax_edge_rate_limits is 'Edge Function giriş ve sorgu denemeleri için hash tabanlı hız sınırlama sayaçları.';

-- Preserve old empty tables in a restricted archive schema rather than dropping them.
create schema if not exists legacy_archive;
comment on schema legacy_archive is 'Şu anki uygulamada kullanılmayan, boş eski tabloların güvenli arşivi. Tablolar silinmemiştir.';
revoke all on schema legacy_archive from public, anon, authenticated;

do $archive$
declare
  table_name text;
begin
  foreach table_name in array array[
    'direct_messages','follows','room_members','room_drawings',
    'stories','story_likes','story_views','user_settings','blocks'
  ] loop
    if to_regclass('public.' || table_name) is not null
       and to_regclass('legacy_archive.' || table_name) is null then
      execute format('alter table public.%I set schema legacy_archive', table_name);
      execute format(
        'comment on table legacy_archive.%I is %L',
        table_name,
        'Arşivlenmiş, boş ve mevcut ön yüzde/SQL işlevlerinde kullanılmayan eski tablo. Silinmemiştir; gerekirse geri taşınabilir.'
      );
    end if;
  end loop;
end;
$archive$;

revoke all on all tables in schema legacy_archive from public, anon, authenticated;
notify pgrst, 'reload schema';

commit;
