grant select on public.fox_reminder_jobs to authenticated;
drop policy if exists fox_reminders_owner_read on public.fox_reminder_jobs;
create policy fox_reminders_owner_read on public.fox_reminder_jobs for select to authenticated using (user_id = auth.uid());
