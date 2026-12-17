-- Staging-only review migration: complete family read isolation and guard family ownership.
-- Apply in Supabase project vohbfgeidvnybkplnfci ONLY after testing the app
-- deployment that writes family_id on new calendar events.
-- Does not copy or delete existing family/person/calendar data.
BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.organizations WHERE name = 'Hjertstedt Staging')
     OR NOT EXISTS (
       SELECT 1 FROM public.family_users fu
       JOIN public.organizations o ON o.id = fu.family_id
       JOIN auth.users u ON u.id = fu.user_id
       WHERE o.name = 'Hjertstedt Staging'
         AND lower(u.email) = 'oskar@hjertstedts.se'
         AND fu.role = 'owner'
     ) THEN
    RAISE EXCEPTION 'Staging owner/family not verified. Nothing changed.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.persons WHERE family_id IS NULL)
     OR EXISTS (SELECT 1 FROM public.calendar_events WHERE family_id IS NULL) THEN
    RAISE EXCEPTION 'Records without family_id exist. Nothing changed.';
  END IF;
END $$;

-- Family lookups and member listings are scoped to authenticated membership.
ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.family_users ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS family_organizations_select ON public.organizations;
CREATE POLICY family_organizations_select ON public.organizations
  FOR SELECT TO authenticated
  USING (public.is_family_member(id));

DROP POLICY IF EXISTS family_users_select ON public.family_users;
CREATE POLICY family_users_select ON public.family_users
  FOR SELECT TO authenticated
  USING (public.is_family_member(family_id));

-- No client INSERT/UPDATE/DELETE policies on organizations or family_users:
-- invitations and family provisioning must use an authenticated server flow.
-- This avoids giving a client the ability to assign itself another family.

-- Strengthen existing participant-link deletion so both ends belong to
-- the same family (the same constraint already applies to SELECT/INSERT).
DROP POLICY IF EXISTS family_links_delete ON public.event_persons;
CREATE POLICY family_links_delete ON public.event_persons
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.calendar_events e
      JOIN public.persons p ON p.id = event_persons.person_id
      WHERE e.id = event_persons.event_id
        AND e.family_id = p.family_id
        AND public.is_family_admin(e.family_id)
    )
  );

-- Require every future person/event to have an explicit family_id.
ALTER TABLE public.persons ALTER COLUMN family_id SET NOT NULL;
ALTER TABLE public.calendar_events ALTER COLUMN family_id SET NOT NULL;

-- Fail safely if the old cross-family read policies still exist.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename IN ('persons','calendar_events','event_persons')
      AND (policyname LIKE 'staging_%' OR (cmd = 'SELECT' AND qual = 'true'))
  ) THEN
    RAISE EXCEPTION 'Open legacy read policy detected. Changes rolled back.';
  END IF;
END $$;

COMMIT;

SELECT tablename, policyname, cmd
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN ('organizations','family_users','persons','calendar_events','event_persons')
ORDER BY tablename, policyname;
