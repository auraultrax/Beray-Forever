-- Keep automatic report de-duplication working without exposing other users' reports.
begin;
drop policy if exists aurax_reports_select_admin on public.reports;
drop policy if exists aurax_reports_select_owner_or_admin on public.reports;
create policy aurax_reports_select_owner_or_admin
on public.reports for select to authenticated
using (
  coalesce(data ->> 'authUid','') = auth.uid()::text
  or public.aurax_base_is_admin(auth.uid())
);
comment on table public.reports is 'Kullanıcı şikâyetleri ve otomatik güvenlik incelemeleri. Kullanıcı yalnızca kendi kayıtlarını görür; sistem yöneticisi tüm kayıtları inceler.';
notify pgrst, 'reload schema';
commit;
