-- Permit a higher authority to issue a routed telegram directly to its own subordinate organization.
-- Requests from a subordinate to its authority, or between sibling units, still require authority approval.
CREATE OR REPLACE FUNCTION public.route_telegram(
  p_telegram_id integer,
  p_from_organization_id uuid,
  p_to_organization_id uuid,
  p_forwarded_by_user_id integer,
  p_note text,
  p_allow_draft boolean
)
RETURNS public.telegram_routes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  telegram_row public.telegrams%rowtype;
  source_org public.organizations%rowtype;
  target_org public.organizations%rowtype;
  route_row public.telegram_routes%rowtype;
  source_settings public.department_settings%rowtype;
  destination_settings public.department_settings%rowtype;
  source_governorate uuid;
  target_governorate uuid;
  route_official_date timestamptz;
  route_serial_year integer;
  incoming_serial_year integer;
  route_serial integer;
  incoming_serial integer;
  route_serial_code varchar(48);
  incoming_serial_code varchar(48);
  requires_approval boolean := true;
  note_value text := nullif(trim(coalesce(p_note, '')), '');
BEGIN
  IF p_from_organization_id = p_to_organization_id THEN
    RAISE EXCEPTION USING
      errcode = '22023',
      message = 'Source and destination organizations must differ';
  END IF;

  SELECT * INTO telegram_row
  FROM public.telegrams
  WHERE id = p_telegram_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Telegram not found';
  END IF;

  IF telegram_row."currentOrganizationId" <> p_from_organization_id THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Telegram is not currently assigned to the source organization';
  END IF;

  IF telegram_row.status NOT IN ('approved', 'in_progress', 'forwarded')
     AND NOT (p_allow_draft AND telegram_row.status = 'draft') THEN
    RAISE EXCEPTION USING
      errcode = '22023',
      message = 'Telegram must be approved or in progress before routing';
  END IF;

  SELECT * INTO source_org
  FROM public.organizations
  WHERE id = p_from_organization_id
    AND "isActive" = true;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Source organization is inactive or unavailable';
  END IF;

  SELECT * INTO target_org
  FROM public.organizations
  WHERE id = p_to_organization_id
    AND "isActive" = true;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Destination organization is inactive or unavailable';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.organization_memberships AS membership
    WHERE membership."organizationId" = p_from_organization_id
      AND membership."userId" = p_forwarded_by_user_id
      AND membership."isActive" = true
      AND membership.role IN (
        'system_admin',
        'organization_admin',
        'dispatcher',
        'reviewer'
      )
  ) THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'User is not authorized to route telegrams from this organization';
  END IF;

  WITH RECURSIVE ancestors AS (
    SELECT id, "parentOrganizationId", type
    FROM public.organizations
    WHERE id = source_org.id

    UNION ALL

    SELECT parent.id, parent."parentOrganizationId", parent.type
    FROM public.organizations AS parent
    JOIN ancestors AS child ON parent.id = child."parentOrganizationId"
  )
  SELECT id INTO source_governorate
  FROM ancestors
  WHERE type = 'governorate'
  LIMIT 1;

  WITH RECURSIVE ancestors AS (
    SELECT id, "parentOrganizationId", type
    FROM public.organizations
    WHERE id = target_org.id

    UNION ALL

    SELECT parent.id, parent."parentOrganizationId", parent.type
    FROM public.organizations AS parent
    JOIN ancestors AS child ON parent.id = child."parentOrganizationId"
  )
  SELECT id INTO target_governorate
  FROM ancestors
  WHERE type = 'governorate'
  LIMIT 1;

  IF NOT (
    target_org."parentOrganizationId" = source_org.id
    OR source_org."parentOrganizationId" = target_org.id
    OR (
      source_org."parentOrganizationId" IS NOT NULL
      AND source_org."parentOrganizationId" = target_org."parentOrganizationId"
    )
    OR (source_governorate IS NOT NULL AND target_governorate IS NOT NULL)
  ) THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Telegram routing must follow the police hierarchy';
  END IF;
  -- A parent authority may issue directly to its own child organizations.
  -- All other permitted handoffs remain subject to higher-authority approval.
  requires_approval := target_org."parentOrganizationId" IS DISTINCT FROM source_org.id;
  INSERT INTO public.telegram_routes (
    "telegramId",
    "fromOrganizationId",
    "toOrganizationId",
    "forwardedByUserId",
    status,
    "approvalStatus",
    note
  )
  VALUES (
    p_telegram_id,
    p_from_organization_id,
    p_to_organization_id,
    p_forwarded_by_user_id,
    'sent',
    CASE WHEN requires_approval THEN 'pending' ELSE 'not_required' END,
    note_value
  )
  RETURNING * INTO route_row;

  IF requires_approval THEN
    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    )
    VALUES (
      p_telegram_id,
      p_forwarded_by_user_id,
      'telegram.route.requested',
      telegram_row.status,
      telegram_row.status,
      note_value,
      jsonb_build_object(
        'routeId', route_row.id,
        'toOrganizationId', p_to_organization_id
      )::text
    );
  ELSE
    SELECT * INTO source_settings
    FROM public.department_settings
    WHERE "organizationId" = source_org.id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Outgoing serial settings are missing for the issuing authority';
    END IF;

    SELECT * INTO destination_settings
    FROM public.department_settings
    WHERE "organizationId" = target_org.id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Incoming serial settings are missing for the receiving organization';
    END IF;

    route_official_date := coalesce(
      telegram_row."telegramDate",
      telegram_row."createdAt",
      now()
    );
    route_serial_year := extract(
      year FROM route_official_date AT TIME ZONE
        coalesce(nullif(source_settings.timezone, ''), 'Asia/Damascus')
    )::integer;
    incoming_serial_year := extract(
      year FROM route_official_date AT TIME ZONE
        coalesce(nullif(destination_settings.timezone, ''), 'Asia/Damascus')
    )::integer;

    route_serial := public.allocate_organization_serial(
      source_org.id,
      'outgoing',
      route_serial_year
    );
    incoming_serial := public.allocate_organization_serial(
      target_org.id,
      'incoming',
      incoming_serial_year
    );

    route_serial_code :=
      coalesce(nullif(source_settings."serialPrefix", ''), 'POL') || '-' ||
      to_char(
        route_official_date AT TIME ZONE
          coalesce(nullif(source_settings.timezone, ''), 'Asia/Damascus'),
        'YYYY-MM-DD'
      ) || '-' || lpad(route_serial::text, 5, '0');
    incoming_serial_code :=
      coalesce(nullif(destination_settings."incomingSerialPrefix", ''), 'IN') || '-' ||
      to_char(
        route_official_date AT TIME ZONE
          coalesce(nullif(destination_settings.timezone, ''), 'Asia/Damascus'),
        'YYYY-MM-DD'
      ) || '-' || lpad(incoming_serial::text, 5, '0');

    UPDATE public.telegram_routes
    SET "routeSerialNumber" = route_serial,
        "routeSerialOrganizationId" = source_org.id,
        "routeSerialYear" = route_serial_year,
        "routeSerialCode" = route_serial_code,
        "incomingSerialNumber" = incoming_serial,
        "incomingSerialYear" = incoming_serial_year,
        "incomingSerialCode" = incoming_serial_code
    WHERE id = route_row.id
    RETURNING * INTO route_row;

    UPDATE public.telegrams
    SET "currentOrganizationId" = p_to_organization_id,
        status = 'forwarded',
        "workflowReason" = note_value,
        "updatedAt" = now()
    WHERE id = p_telegram_id;

    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    )
    VALUES (
      p_telegram_id,
      p_forwarded_by_user_id,
      'telegram.route',
      telegram_row.status,
      'forwarded',
      note_value,
      jsonb_build_object(
        'routeId', route_row.id,
        'toOrganizationId', p_to_organization_id
      )::text
    );
  END IF;

  RETURN route_row;
END;
$$;


REVOKE ALL ON FUNCTION public.route_telegram(integer, uuid, uuid, integer, text, boolean)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.route_telegram(integer, uuid, uuid, integer, text, boolean)
  TO service_role;
