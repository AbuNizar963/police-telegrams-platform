-- Annual organization-facing serial numbers.
-- The global serialNumber remains an immutable, globally unique internal identifier.
-- Official numbers restart per calendar year, organization, and direction.

CREATE TABLE IF NOT EXISTS public.organization_serial_counters (
  "organizationId" uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  direction text NOT NULL CHECK (direction IN ('outgoing', 'incoming')),
  "serialYear" integer NOT NULL CHECK ("serialYear" BETWEEN 1 AND 9999),
  "nextSerial" integer NOT NULL CHECK ("nextSerial" > 0),
  "updatedAt" timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY ("organizationId", direction, "serialYear")
);

REVOKE ALL ON TABLE public.organization_serial_counters FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_counters TO service_role;

CREATE TABLE IF NOT EXISTS public.organization_serial_reservations (
  "organizationId" uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  direction text NOT NULL CHECK (direction IN ('outgoing', 'incoming')),
  "serialYear" integer NOT NULL CHECK ("serialYear" BETWEEN 1 AND 9999),
  "serialNumber" integer NOT NULL CHECK ("serialNumber" > 0),
  "createdAt" timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY ("organizationId", direction, "serialYear", "serialNumber")
);

REVOKE ALL ON TABLE public.organization_serial_reservations FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_reservations TO service_role;

ALTER TABLE public.telegrams
  ADD COLUMN IF NOT EXISTS "organizationSerialYear" integer;

ALTER TABLE public.telegram_routes
  ADD COLUMN IF NOT EXISTS "routeSerialOrganizationId" uuid REFERENCES public.organizations(id),
  ADD COLUMN IF NOT EXISTS "routeSerialYear" integer,
  ADD COLUMN IF NOT EXISTS "incomingSerialYear" integer;

-- Backfill historical years without changing any historical serial number/code.
UPDATE public.telegrams AS telegram
SET "organizationSerialYear" = extract(
  year FROM coalesce(telegram."telegramDate", telegram."createdAt")
    AT TIME ZONE coalesce(
      (
        SELECT nullif(settings.timezone, '')
        FROM public.department_settings AS settings
        WHERE settings."organizationId" = telegram."organizationId"
      ),
      'Asia/Damascus'
    )
)::integer
WHERE telegram."organizationSerialNumber" IS NOT NULL
  AND telegram."organizationSerialYear" IS NULL;

UPDATE public.telegram_routes AS route
SET "routeSerialOrganizationId" = CASE
  WHEN route."routeSerialNumber" IS NULL THEN NULL
  WHEN route."approvalStatus" = 'approved'
    THEN coalesce(source_organization."parentOrganizationId", route."fromOrganizationId")
  ELSE route."fromOrganizationId"
END
FROM public.organizations AS source_organization
WHERE source_organization.id = route."fromOrganizationId"
  AND route."routeSerialNumber" IS NOT NULL
  AND route."routeSerialOrganizationId" IS NULL;

UPDATE public.telegram_routes AS route
SET
  "routeSerialYear" = CASE
    WHEN route."routeSerialNumber" IS NOT NULL THEN extract(
      year FROM coalesce(telegram."telegramDate", telegram."createdAt", route."createdAt")
        AT TIME ZONE coalesce(
          (SELECT nullif(settings.timezone, '') FROM public.department_settings AS settings
           WHERE settings."organizationId" = coalesce(route."routeSerialOrganizationId", route."fromOrganizationId")),
          'Asia/Damascus'
        )
    )::integer
    ELSE NULL
  END,
  "incomingSerialYear" = CASE
    WHEN route."incomingSerialNumber" IS NOT NULL THEN extract(
      year FROM coalesce(telegram."telegramDate", telegram."createdAt", route."createdAt")
        AT TIME ZONE coalesce(
          (SELECT nullif(settings.timezone, '') FROM public.department_settings AS settings
           WHERE settings."organizationId" = route."toOrganizationId"),
          'Asia/Damascus'
        )
    )::integer
    ELSE NULL
  END
FROM public.telegrams AS telegram
WHERE telegram.id = route."telegramId"
  AND (
    (route."routeSerialNumber" IS NOT NULL AND route."routeSerialYear" IS NULL)
    OR
    (route."incomingSerialNumber" IS NOT NULL AND route."incomingSerialYear" IS NULL)
  );

-- Fail safely rather than altering old records if the historical data already
-- contains duplicate official numbers in the same organization/year/direction.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.telegrams
    WHERE "organizationSerialNumber" IS NOT NULL AND "organizationSerialYear" IS NULL
  ) THEN
    RAISE EXCEPTION 'Could not determine the official year for an existing telegram serial';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.telegram_routes
    WHERE ("routeSerialNumber" IS NOT NULL AND "routeSerialYear" IS NULL)
       OR ("incomingSerialNumber" IS NOT NULL AND "incomingSerialYear" IS NULL)
  ) THEN
    RAISE EXCEPTION 'Could not determine the official year for an existing route serial';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.telegrams
    WHERE "organizationSerialNumber" IS NOT NULL
    GROUP BY "organizationId", "organizationSerialYear", "organizationSerialNumber"
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Historical duplicate outgoing organization serials exist; resolve them before enabling annual uniqueness';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.telegram_routes
    WHERE "routeSerialNumber" IS NOT NULL
    GROUP BY "routeSerialOrganizationId", "routeSerialYear", "routeSerialNumber"
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Historical duplicate route outgoing serials exist; resolve them before enabling annual uniqueness';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.telegram_routes
    WHERE "incomingSerialNumber" IS NOT NULL
    GROUP BY "toOrganizationId", "incomingSerialYear", "incomingSerialNumber"
    HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Historical duplicate incoming organization serials exist; resolve them before enabling annual uniqueness';
  END IF;
END;
$$;

DO $
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.telegrams'::regclass
      AND conname = 'telegrams_org_serial_year_consistency'
  ) THEN
    ALTER TABLE public.telegrams
      ADD CONSTRAINT telegrams_org_serial_year_consistency
      CHECK (("organizationSerialNumber" IS NULL) = ("organizationSerialYear" IS NULL))
      NOT VALID;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.telegram_routes'::regclass
      AND conname = 'telegram_routes_outgoing_serial_year_consistency'
  ) THEN
    ALTER TABLE public.telegram_routes
      ADD CONSTRAINT telegram_routes_outgoing_serial_year_consistency
      CHECK (("routeSerialNumber" IS NULL) = ("routeSerialYear" IS NULL))
      NOT VALID;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.telegram_routes'::regclass
      AND conname = 'telegram_routes_incoming_serial_year_consistency'
  ) THEN
    ALTER TABLE public.telegram_routes
      ADD CONSTRAINT telegram_routes_incoming_serial_year_consistency
      CHECK (("incomingSerialNumber" IS NULL) = ("incomingSerialYear" IS NULL))
      NOT VALID;
  END IF;
END;
$;

ALTER TABLE public.telegrams
  VALIDATE CONSTRAINT telegrams_org_serial_year_consistency;
ALTER TABLE public.telegram_routes
  VALIDATE CONSTRAINT telegram_routes_outgoing_serial_year_consistency;
ALTER TABLE public.telegram_routes
  VALIDATE CONSTRAINT telegram_routes_incoming_serial_year_consistency;

CREATE UNIQUE INDEX IF NOT EXISTS telegrams_org_year_serial_unique_idx
  ON public.telegrams ("organizationId", "organizationSerialYear", "organizationSerialNumber")
  WHERE "organizationSerialNumber" IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS telegram_routes_outgoing_year_serial_unique_idx
  ON public.telegram_routes ("routeSerialOrganizationId", "routeSerialYear", "routeSerialNumber")
  WHERE "routeSerialNumber" IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS telegram_routes_incoming_year_serial_unique_idx
  ON public.telegram_routes ("toOrganizationId", "incomingSerialYear", "incomingSerialNumber")
  WHERE "incomingSerialNumber" IS NOT NULL;

CREATE OR REPLACE FUNCTION public.set_telegram_organization_serial_year()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
BEGIN
  IF NEW."organizationSerialNumber" IS NULL THEN
    NEW."organizationSerialYear" := NULL;
    RETURN NEW;
  END IF;

  SELECT coalesce(nullif(settings.timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings AS settings
  WHERE settings."organizationId" = NEW."organizationId";

  NEW."organizationSerialYear" := extract(
    year FROM coalesce(NEW."telegramDate", NEW."createdAt", now())
      AT TIME ZONE coalesce(organization_timezone, 'Asia/Damascus')
  )::integer;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS telegrams_set_organization_serial_year ON public.telegrams;
CREATE TRIGGER telegrams_set_organization_serial_year
BEFORE INSERT OR UPDATE OF
  "organizationId", "organizationSerialNumber", "telegramDate", "createdAt"
ON public.telegrams
FOR EACH ROW
EXECUTE FUNCTION public.set_telegram_organization_serial_year();

CREATE OR REPLACE FUNCTION public.set_route_organization_serial_year()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  telegram_date timestamptz;
  source_timezone text;
  destination_timezone text;
BEGIN
  SELECT coalesce(telegram."telegramDate", telegram."createdAt", NEW."createdAt")
    INTO telegram_date
  FROM public.telegrams AS telegram
  WHERE telegram.id = NEW."telegramId";

  IF NEW."routeSerialNumber" IS NOT NULL THEN
    NEW."routeSerialOrganizationId" := coalesce(
      NEW."routeSerialOrganizationId",
      NEW."fromOrganizationId"
    );
  ELSE
    NEW."routeSerialOrganizationId" := NULL;
  END IF;

  SELECT coalesce(nullif(settings.timezone, ''), 'Asia/Damascus')
    INTO source_timezone
  FROM public.department_settings AS settings
  WHERE settings."organizationId" = coalesce(
    NEW."routeSerialOrganizationId",
    NEW."fromOrganizationId"
  );

  SELECT coalesce(nullif(settings.timezone, ''), 'Asia/Damascus')
    INTO destination_timezone
  FROM public.department_settings AS settings
  WHERE settings."organizationId" = NEW."toOrganizationId";

  IF NEW."routeSerialNumber" IS NULL THEN
    NEW."routeSerialYear" := NULL;
  ELSIF NEW."routeSerialYear" IS NULL THEN
    NEW."routeSerialYear" := coalesce(
      nullif(
        substring(NEW."routeSerialCode" from '([0-9]{4})-[0-9]{2}-[0-9]{2}-[0-9]+

  IF NEW."incomingSerialNumber" IS NULL THEN
    NEW."incomingSerialYear" := NULL;
  ELSIF NEW."incomingSerialYear" IS NULL THEN
    NEW."incomingSerialYear" := coalesce(
      nullif(
        substring(NEW."incomingSerialCode" from '([0-9]{4})-[0-9]{2}-[0-9]{2}-[0-9]+

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS telegram_routes_set_organization_serial_year ON public.telegram_routes;
CREATE TRIGGER telegram_routes_set_organization_serial_year
BEFORE INSERT OR UPDATE OF
  "telegramId", "fromOrganizationId", "toOrganizationId",
  "routeSerialNumber", "incomingSerialNumber", "createdAt"
ON public.telegram_routes
FOR EACH ROW
EXECUTE FUNCTION public.set_route_organization_serial_year();

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_telegram_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."organizationSerialNumber" IS NOT NULL AND OLD."organizationSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear"
      AND "serialNumber" = OLD."organizationSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."organizationSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_route_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."routeSerialNumber" IS NOT NULL AND OLD."routeSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = coalesce(OLD."routeSerialOrganizationId", OLD."fromOrganizationId")
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear"
      AND "serialNumber" = OLD."routeSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."routeSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."fromOrganizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear";
  END IF;

  IF OLD."incomingSerialNumber" IS NOT NULL AND OLD."incomingSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear"
      AND "serialNumber" = OLD."incomingSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."incomingSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_direction IS NULL OR p_direction NOT IN ('outgoing', 'incoming') THEN
    RAISE EXCEPTION 'Invalid serial direction' USING ERRCODE = '22023';
  END IF;
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := CASE
    WHEN p_direction = 'incoming'
      THEN greatest(coalesce(settings_row."incomingSerialStart", settings_row."serialStart", 1), 1)
    ELSE greatest(coalesce(settings_row."serialStart", 1), 1)
  END;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, p_direction, p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO candidate
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  candidate := greatest(configured_start, coalesce(candidate, configured_start));

  IF p_direction = 'outgoing' THEN
    WITH used AS (
      SELECT "organizationSerialNumber"::bigint AS serial
      FROM public.telegrams
      WHERE "organizationId" = p_organization_id
        AND "organizationSerialYear" = p_serial_year
        AND "organizationSerialNumber" IS NOT NULL
        AND "organizationSerialNumber" >= candidate
      UNION
      SELECT "routeSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "routeSerialOrganizationId" = p_organization_id
        AND "routeSerialYear" = p_serial_year
        AND "routeSerialNumber" IS NOT NULL
        AND "routeSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'outgoing'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  ELSE
    WITH used AS (
      SELECT "incomingSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "toOrganizationId" = p_organization_id
        AND "incomingSerialYear" = p_serial_year
        AND "incomingSerialNumber" IS NOT NULL
        AND "incomingSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'incoming'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  END IF;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, p_direction, p_serial_year, candidate::integer);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = (candidate + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year;

  RETURN candidate::integer;
END;
$$;

-- Backward-compatible wrapper: older callers receive the current year in the
-- organization's own timezone. Date-specific callers use the three-argument API.
CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.allocate_organization_serial(p_organization_id, p_direction, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  SELECT greatest(configured_start, coalesce(counter."nextSerial", configured_start))::bigint
    INTO candidate
  FROM (SELECT 1) AS seed
  LEFT JOIN public.organization_serial_counters AS counter
    ON counter."organizationId" = p_organization_id
   AND counter.direction = 'outgoing'
   AND counter."serialYear" = p_serial_year;

  WITH used AS (
    SELECT "organizationSerialNumber"::bigint AS serial
    FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" IS NOT NULL
      AND "organizationSerialNumber" >= candidate
    UNION
    SELECT "routeSerialNumber"::bigint AS serial
    FROM public.telegram_routes
    WHERE "routeSerialOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" IS NOT NULL
      AND "routeSerialNumber" >= candidate
    UNION
    SELECT "serialNumber"::bigint AS serial
    FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" >= candidate
  ),
  gaps AS (
    SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
    FROM used
  )
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
    ELSE coalesce(
      (SELECT serial + 1 FROM gaps
       WHERE next_serial IS NULL OR next_serial > serial + 1
       ORDER BY serial LIMIT 1),
      candidate
    )
  END INTO candidate;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;
  RETURN candidate::integer;
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.preview_organization_outgoing_serial(p_organization_id, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  next_serial bigint;
BEGIN
  IF p_serial_number IS NULL OR p_serial_year IS NULL OR p_serial_number < 1 OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid organization serial number or year'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  IF p_serial_number < configured_start THEN
    RAISE EXCEPTION 'Telegram serial number is below the configured starting number'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, 'outgoing', p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO next_serial
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.telegram_routes
    WHERE "routeSerialOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" = p_serial_number
  ) THEN
    RAISE EXCEPTION 'رقم البرقية مستخدم بالفعل لهذه الجهة'
      USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, 'outgoing', p_serial_year, p_serial_number);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = greatest(next_serial, p_serial_number + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year;

  RETURN p_serial_number;
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.reserve_organization_outgoing_serial(
    p_organization_id, p_serial_number, serial_year
  );
END;
$$;

REVOKE ALL ON TABLE public.organization_serial_counters FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_counters TO service_role;
REVOKE ALL ON TABLE public.organization_serial_reservations FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_reservations TO service_role;

REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text)
  TO service_role;

REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  TO service_role;

REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  TO service_role;

REVOKE ALL ON FUNCTION public.set_telegram_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_route_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.approve_telegram_route(
  p_route_id integer,
  p_approver_user_id integer,
  p_approved boolean,
  p_reason text DEFAULT NULL
)
RETURNS public.telegram_routes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  route_row public.telegram_routes%ROWTYPE;
  telegram_row public.telegrams%ROWTYPE;
  source_org public.organizations%ROWTYPE;
  approver_org_id uuid;
  route_serial integer;
  route_serial_code varchar(48);
  route_serial_year integer;
  settings_row public.department_settings%ROWTYPE;
  reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  SELECT * INTO route_row
  FROM public.telegram_routes
  WHERE id = p_route_id
  FOR UPDATE;

  IF NOT FOUND OR route_row."approvalStatus" <> 'pending' THEN
    RAISE EXCEPTION USING errcode = '22023', message = 'Route is not awaiting approval';
  END IF;

  SELECT * INTO telegram_row
  FROM public.telegrams
  WHERE id = route_row."telegramId"
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Telegram not found';
  END IF;

  SELECT * INTO source_org
  FROM public.organizations
  WHERE id = route_row."fromOrganizationId";

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Source organization not found';
  END IF;

  SELECT membership."organizationId"
    INTO approver_org_id
  FROM public.organization_memberships AS membership
  WHERE membership."userId" = p_approver_user_id
    AND membership."isActive" = true
    AND membership.role IN ('system_admin', 'organization_admin', 'reviewer')
    AND membership."organizationId" = source_org."parentOrganizationId"
  LIMIT 1;

  IF NOT EXISTS (
    SELECT 1 FROM public.users AS user_row
    WHERE user_row.id = p_approver_user_id AND user_row.role = 'admin'
  ) AND approver_org_id IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Only the immediate higher authority may decide this route';
  END IF;

  IF NOT p_approved AND reason_value IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '22023',
      message = 'A reason is required when rejecting a route';
  END IF;

  IF p_approved AND route_row."routeSerialNumber" IS NULL THEN
    IF approver_org_id IS NULL THEN
      SELECT id INTO approver_org_id
      FROM public.organizations
      WHERE id = source_org."parentOrganizationId";
    END IF;

    SELECT * INTO settings_row
    FROM public.department_settings
    WHERE "organizationId" = approver_org_id;

    route_serial_year := extract(
      year FROM coalesce(telegram_row."telegramDate", telegram_row."createdAt")
        AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus')
    )::integer;
    route_serial := public.allocate_organization_serial(
      approver_org_id,
      'outgoing',
      route_serial_year
    );

    route_serial_code := coalesce(nullif(settings_row."serialPrefix", ''), 'POL') || '-' ||
      to_char(
        coalesce(telegram_row."telegramDate", telegram_row."createdAt")
          AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus'),
        'YYYY-MM-DD'
      ) || '-' || lpad(route_serial::text, 5, '0');
  ELSE
    route_serial := route_row."routeSerialNumber";
    route_serial_code := route_row."routeSerialCode";
  END IF;

  UPDATE public.telegram_routes
  SET "approvalStatus" = CASE WHEN p_approved THEN 'approved' ELSE 'rejected' END,
      "approvedByUserId" = p_approver_user_id,
      "approvedAt" = now(),
      "approvalReason" = reason_value,
      "routeSerialNumber" = route_serial,
      "routeSerialCode" = route_serial_code,
      "routeSerialOrganizationId" = coalesce(
        CASE WHEN route_serial IS NOT NULL THEN approver_org_id ELSE NULL END,
        route_row."routeSerialOrganizationId"
      ),
      "routeSerialYear" = coalesce(route_serial_year, route_row."routeSerialYear")
  WHERE id = p_route_id
  RETURNING * INTO route_row;

  IF p_approved THEN
    UPDATE public.telegrams
    SET "currentOrganizationId" = route_row."toOrganizationId",
        status = 'forwarded',
        "workflowReason" = coalesce(route_row.note, "workflowReason"),
        "updatedAt" = now()
    WHERE id = route_row."telegramId";

    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.approved',
      telegram_row.status, 'forwarded', reason_value,
      jsonb_build_object(
        'routeId', route_row.id,
        'routeSerialCode', route_row."routeSerialCode",
        'approvedByUserId', p_approver_user_id,
        'fromOrganizationId', route_row."fromOrganizationId",
        'toOrganizationId', route_row."toOrganizationId"
      )::text
    );
  ELSE
    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.rejected',
      telegram_row.status, telegram_row.status, reason_value,
      jsonb_build_object('routeId', route_row.id, 'rejectedByUserId', p_approver_user_id)::text
    );
  END IF;

  RETURN route_row;
END;
$$;

),
        ''
      )::integer,
      extract(
        year FROM coalesce(telegram_date, NEW."createdAt", now())
          AT TIME ZONE coalesce(source_timezone, 'Asia/Damascus')
      )::integer
    );
  END IF;

  IF NEW."incomingSerialNumber" IS NULL THEN
    NEW."incomingSerialYear" := NULL;
  ELSE
    NEW."incomingSerialYear" := extract(
      year FROM coalesce(telegram_date, NEW."createdAt", now())
        AT TIME ZONE coalesce(destination_timezone, 'Asia/Damascus')
    )::integer;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS telegram_routes_set_organization_serial_year ON public.telegram_routes;
CREATE TRIGGER telegram_routes_set_organization_serial_year
BEFORE INSERT OR UPDATE OF
  "telegramId", "fromOrganizationId", "toOrganizationId",
  "routeSerialNumber", "incomingSerialNumber", "createdAt"
ON public.telegram_routes
FOR EACH ROW
EXECUTE FUNCTION public.set_route_organization_serial_year();

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_telegram_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."organizationSerialNumber" IS NOT NULL AND OLD."organizationSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear"
      AND "serialNumber" = OLD."organizationSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."organizationSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_route_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."routeSerialNumber" IS NOT NULL AND OLD."routeSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = coalesce(OLD."routeSerialOrganizationId", OLD."fromOrganizationId")
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear"
      AND "serialNumber" = OLD."routeSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."routeSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."fromOrganizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear";
  END IF;

  IF OLD."incomingSerialNumber" IS NOT NULL AND OLD."incomingSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear"
      AND "serialNumber" = OLD."incomingSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."incomingSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_direction IS NULL OR p_direction NOT IN ('outgoing', 'incoming') THEN
    RAISE EXCEPTION 'Invalid serial direction' USING ERRCODE = '22023';
  END IF;
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := CASE
    WHEN p_direction = 'incoming'
      THEN greatest(coalesce(settings_row."incomingSerialStart", settings_row."serialStart", 1), 1)
    ELSE greatest(coalesce(settings_row."serialStart", 1), 1)
  END;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, p_direction, p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO candidate
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  candidate := greatest(configured_start, coalesce(candidate, configured_start));

  IF p_direction = 'outgoing' THEN
    WITH used AS (
      SELECT "organizationSerialNumber"::bigint AS serial
      FROM public.telegrams
      WHERE "organizationId" = p_organization_id
        AND "organizationSerialYear" = p_serial_year
        AND "organizationSerialNumber" IS NOT NULL
        AND "organizationSerialNumber" >= candidate
      UNION
      SELECT "routeSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "fromOrganizationId" = p_organization_id
        AND "routeSerialYear" = p_serial_year
        AND "routeSerialNumber" IS NOT NULL
        AND "routeSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'outgoing'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  ELSE
    WITH used AS (
      SELECT "incomingSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "toOrganizationId" = p_organization_id
        AND "incomingSerialYear" = p_serial_year
        AND "incomingSerialNumber" IS NOT NULL
        AND "incomingSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'incoming'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  END IF;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, p_direction, p_serial_year, candidate::integer);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = (candidate + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year;

  RETURN candidate::integer;
END;
$$;

-- Backward-compatible wrapper: older callers receive the current year in the
-- organization's own timezone. Date-specific callers use the three-argument API.
CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.allocate_organization_serial(p_organization_id, p_direction, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  SELECT greatest(configured_start, coalesce(counter."nextSerial", configured_start))::bigint
    INTO candidate
  FROM (SELECT 1) AS seed
  LEFT JOIN public.organization_serial_counters AS counter
    ON counter."organizationId" = p_organization_id
   AND counter.direction = 'outgoing'
   AND counter."serialYear" = p_serial_year;

  WITH used AS (
    SELECT "organizationSerialNumber"::bigint AS serial
    FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" IS NOT NULL
      AND "organizationSerialNumber" >= candidate
    UNION
    SELECT "routeSerialNumber"::bigint AS serial
    FROM public.telegram_routes
    WHERE "fromOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" IS NOT NULL
      AND "routeSerialNumber" >= candidate
    UNION
    SELECT "serialNumber"::bigint AS serial
    FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" >= candidate
  ),
  gaps AS (
    SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
    FROM used
  )
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
    ELSE coalesce(
      (SELECT serial + 1 FROM gaps
       WHERE next_serial IS NULL OR next_serial > serial + 1
       ORDER BY serial LIMIT 1),
      candidate
    )
  END INTO candidate;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;
  RETURN candidate::integer;
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.preview_organization_outgoing_serial(p_organization_id, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  next_serial bigint;
BEGIN
  IF p_serial_number IS NULL OR p_serial_year IS NULL OR p_serial_number < 1 OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid organization serial number or year'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  IF p_serial_number < configured_start THEN
    RAISE EXCEPTION 'Telegram serial number is below the configured starting number'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, 'outgoing', p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO next_serial
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.telegram_routes
    WHERE "fromOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" = p_serial_number
  ) THEN
    RAISE EXCEPTION 'رقم البرقية مستخدم بالفعل لهذه الجهة'
      USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, 'outgoing', p_serial_year, p_serial_number);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = greatest(next_serial, p_serial_number + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year;

  RETURN p_serial_number;
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.reserve_organization_outgoing_serial(
    p_organization_id, p_serial_number, serial_year
  );
END;
$$;

REVOKE ALL ON TABLE public.organization_serial_counters FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_counters TO service_role;
REVOKE ALL ON TABLE public.organization_serial_reservations FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_reservations TO service_role;

REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text)
  TO service_role;

REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  TO service_role;

REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  TO service_role;

REVOKE ALL ON FUNCTION public.set_telegram_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_route_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.approve_telegram_route(
  p_route_id integer,
  p_approver_user_id integer,
  p_approved boolean,
  p_reason text DEFAULT NULL
)
RETURNS public.telegram_routes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  route_row public.telegram_routes%ROWTYPE;
  telegram_row public.telegrams%ROWTYPE;
  source_org public.organizations%ROWTYPE;
  approver_org_id uuid;
  route_serial integer;
  route_serial_code varchar(48);
  route_serial_year integer;
  settings_row public.department_settings%ROWTYPE;
  reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  SELECT * INTO route_row
  FROM public.telegram_routes
  WHERE id = p_route_id
  FOR UPDATE;

  IF NOT FOUND OR route_row."approvalStatus" <> 'pending' THEN
    RAISE EXCEPTION USING errcode = '22023', message = 'Route is not awaiting approval';
  END IF;

  SELECT * INTO telegram_row
  FROM public.telegrams
  WHERE id = route_row."telegramId"
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Telegram not found';
  END IF;

  SELECT * INTO source_org
  FROM public.organizations
  WHERE id = route_row."fromOrganizationId";

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Source organization not found';
  END IF;

  SELECT membership."organizationId"
    INTO approver_org_id
  FROM public.organization_memberships AS membership
  WHERE membership."userId" = p_approver_user_id
    AND membership."isActive" = true
    AND membership.role IN ('system_admin', 'organization_admin', 'reviewer')
    AND membership."organizationId" = source_org."parentOrganizationId"
  LIMIT 1;

  IF NOT EXISTS (
    SELECT 1 FROM public.users AS user_row
    WHERE user_row.id = p_approver_user_id AND user_row.role = 'admin'
  ) AND approver_org_id IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Only the immediate higher authority may decide this route';
  END IF;

  IF NOT p_approved AND reason_value IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '22023',
      message = 'A reason is required when rejecting a route';
  END IF;

  IF p_approved AND route_row."routeSerialNumber" IS NULL THEN
    IF approver_org_id IS NULL THEN
      SELECT id INTO approver_org_id
      FROM public.organizations
      WHERE id = source_org."parentOrganizationId";
    END IF;

    SELECT * INTO settings_row
    FROM public.department_settings
    WHERE "organizationId" = approver_org_id;

    route_serial_year := extract(
      year FROM coalesce(telegram_row."telegramDate", telegram_row."createdAt")
        AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus')
    )::integer;
    route_serial := public.allocate_organization_serial(
      approver_org_id,
      'outgoing',
      route_serial_year
    );

    route_serial_code := coalesce(nullif(settings_row."serialPrefix", ''), 'POL') || '-' ||
      to_char(
        coalesce(telegram_row."telegramDate", telegram_row."createdAt")
          AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus'),
        'YYYY-MM-DD'
      ) || '-' || lpad(route_serial::text, 5, '0');
  ELSE
    route_serial := route_row."routeSerialNumber";
    route_serial_code := route_row."routeSerialCode";
  END IF;

  UPDATE public.telegram_routes
  SET "approvalStatus" = CASE WHEN p_approved THEN 'approved' ELSE 'rejected' END,
      "approvedByUserId" = p_approver_user_id,
      "approvedAt" = now(),
      "approvalReason" = reason_value,
      "routeSerialNumber" = route_serial,
      "routeSerialCode" = route_serial_code,
      "routeSerialYear" = coalesce(route_serial_year, route_row."routeSerialYear")
  WHERE id = p_route_id
  RETURNING * INTO route_row;

  IF p_approved THEN
    UPDATE public.telegrams
    SET "currentOrganizationId" = route_row."toOrganizationId",
        status = 'forwarded',
        "workflowReason" = coalesce(route_row.note, "workflowReason"),
        "updatedAt" = now()
    WHERE id = route_row."telegramId";

    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.approved',
      telegram_row.status, 'forwarded', reason_value,
      jsonb_build_object(
        'routeId', route_row.id,
        'routeSerialCode', route_row."routeSerialCode",
        'approvedByUserId', p_approver_user_id,
        'fromOrganizationId', route_row."fromOrganizationId",
        'toOrganizationId', route_row."toOrganizationId"
      )::text
    );
  ELSE
    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.rejected',
      telegram_row.status, telegram_row.status, reason_value,
      jsonb_build_object('routeId', route_row.id, 'rejectedByUserId', p_approver_user_id)::text
    );
  END IF;

  RETURN route_row;
END;
$$;

),
        ''
      )::integer,
      extract(
        year FROM coalesce(telegram_date, NEW."createdAt", now())
          AT TIME ZONE coalesce(destination_timezone, 'Asia/Damascus')
      )::integer
    );
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS telegram_routes_set_organization_serial_year ON public.telegram_routes;
CREATE TRIGGER telegram_routes_set_organization_serial_year
BEFORE INSERT OR UPDATE OF
  "telegramId", "fromOrganizationId", "toOrganizationId",
  "routeSerialNumber", "incomingSerialNumber", "createdAt"
ON public.telegram_routes
FOR EACH ROW
EXECUTE FUNCTION public.set_route_organization_serial_year();

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_telegram_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."organizationSerialNumber" IS NOT NULL AND OLD."organizationSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear"
      AND "serialNumber" = OLD."organizationSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."organizationSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_route_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."routeSerialNumber" IS NOT NULL AND OLD."routeSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = coalesce(OLD."routeSerialOrganizationId", OLD."fromOrganizationId")
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear"
      AND "serialNumber" = OLD."routeSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."routeSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."fromOrganizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear";
  END IF;

  IF OLD."incomingSerialNumber" IS NOT NULL AND OLD."incomingSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear"
      AND "serialNumber" = OLD."incomingSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."incomingSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_direction IS NULL OR p_direction NOT IN ('outgoing', 'incoming') THEN
    RAISE EXCEPTION 'Invalid serial direction' USING ERRCODE = '22023';
  END IF;
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := CASE
    WHEN p_direction = 'incoming'
      THEN greatest(coalesce(settings_row."incomingSerialStart", settings_row."serialStart", 1), 1)
    ELSE greatest(coalesce(settings_row."serialStart", 1), 1)
  END;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, p_direction, p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO candidate
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  candidate := greatest(configured_start, coalesce(candidate, configured_start));

  IF p_direction = 'outgoing' THEN
    WITH used AS (
      SELECT "organizationSerialNumber"::bigint AS serial
      FROM public.telegrams
      WHERE "organizationId" = p_organization_id
        AND "organizationSerialYear" = p_serial_year
        AND "organizationSerialNumber" IS NOT NULL
        AND "organizationSerialNumber" >= candidate
      UNION
      SELECT "routeSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "fromOrganizationId" = p_organization_id
        AND "routeSerialYear" = p_serial_year
        AND "routeSerialNumber" IS NOT NULL
        AND "routeSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'outgoing'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  ELSE
    WITH used AS (
      SELECT "incomingSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "toOrganizationId" = p_organization_id
        AND "incomingSerialYear" = p_serial_year
        AND "incomingSerialNumber" IS NOT NULL
        AND "incomingSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'incoming'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  END IF;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, p_direction, p_serial_year, candidate::integer);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = (candidate + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year;

  RETURN candidate::integer;
END;
$$;

-- Backward-compatible wrapper: older callers receive the current year in the
-- organization's own timezone. Date-specific callers use the three-argument API.
CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.allocate_organization_serial(p_organization_id, p_direction, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  SELECT greatest(configured_start, coalesce(counter."nextSerial", configured_start))::bigint
    INTO candidate
  FROM (SELECT 1) AS seed
  LEFT JOIN public.organization_serial_counters AS counter
    ON counter."organizationId" = p_organization_id
   AND counter.direction = 'outgoing'
   AND counter."serialYear" = p_serial_year;

  WITH used AS (
    SELECT "organizationSerialNumber"::bigint AS serial
    FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" IS NOT NULL
      AND "organizationSerialNumber" >= candidate
    UNION
    SELECT "routeSerialNumber"::bigint AS serial
    FROM public.telegram_routes
    WHERE "fromOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" IS NOT NULL
      AND "routeSerialNumber" >= candidate
    UNION
    SELECT "serialNumber"::bigint AS serial
    FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" >= candidate
  ),
  gaps AS (
    SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
    FROM used
  )
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
    ELSE coalesce(
      (SELECT serial + 1 FROM gaps
       WHERE next_serial IS NULL OR next_serial > serial + 1
       ORDER BY serial LIMIT 1),
      candidate
    )
  END INTO candidate;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;
  RETURN candidate::integer;
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.preview_organization_outgoing_serial(p_organization_id, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  next_serial bigint;
BEGIN
  IF p_serial_number IS NULL OR p_serial_year IS NULL OR p_serial_number < 1 OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid organization serial number or year'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  IF p_serial_number < configured_start THEN
    RAISE EXCEPTION 'Telegram serial number is below the configured starting number'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, 'outgoing', p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO next_serial
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.telegram_routes
    WHERE "fromOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" = p_serial_number
  ) THEN
    RAISE EXCEPTION 'رقم البرقية مستخدم بالفعل لهذه الجهة'
      USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, 'outgoing', p_serial_year, p_serial_number);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = greatest(next_serial, p_serial_number + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year;

  RETURN p_serial_number;
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.reserve_organization_outgoing_serial(
    p_organization_id, p_serial_number, serial_year
  );
END;
$$;

REVOKE ALL ON TABLE public.organization_serial_counters FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_counters TO service_role;
REVOKE ALL ON TABLE public.organization_serial_reservations FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_reservations TO service_role;

REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text)
  TO service_role;

REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  TO service_role;

REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  TO service_role;

REVOKE ALL ON FUNCTION public.set_telegram_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_route_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.approve_telegram_route(
  p_route_id integer,
  p_approver_user_id integer,
  p_approved boolean,
  p_reason text DEFAULT NULL
)
RETURNS public.telegram_routes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  route_row public.telegram_routes%ROWTYPE;
  telegram_row public.telegrams%ROWTYPE;
  source_org public.organizations%ROWTYPE;
  approver_org_id uuid;
  route_serial integer;
  route_serial_code varchar(48);
  route_serial_year integer;
  settings_row public.department_settings%ROWTYPE;
  reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  SELECT * INTO route_row
  FROM public.telegram_routes
  WHERE id = p_route_id
  FOR UPDATE;

  IF NOT FOUND OR route_row."approvalStatus" <> 'pending' THEN
    RAISE EXCEPTION USING errcode = '22023', message = 'Route is not awaiting approval';
  END IF;

  SELECT * INTO telegram_row
  FROM public.telegrams
  WHERE id = route_row."telegramId"
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Telegram not found';
  END IF;

  SELECT * INTO source_org
  FROM public.organizations
  WHERE id = route_row."fromOrganizationId";

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Source organization not found';
  END IF;

  SELECT membership."organizationId"
    INTO approver_org_id
  FROM public.organization_memberships AS membership
  WHERE membership."userId" = p_approver_user_id
    AND membership."isActive" = true
    AND membership.role IN ('system_admin', 'organization_admin', 'reviewer')
    AND membership."organizationId" = source_org."parentOrganizationId"
  LIMIT 1;

  IF NOT EXISTS (
    SELECT 1 FROM public.users AS user_row
    WHERE user_row.id = p_approver_user_id AND user_row.role = 'admin'
  ) AND approver_org_id IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Only the immediate higher authority may decide this route';
  END IF;

  IF NOT p_approved AND reason_value IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '22023',
      message = 'A reason is required when rejecting a route';
  END IF;

  IF p_approved AND route_row."routeSerialNumber" IS NULL THEN
    IF approver_org_id IS NULL THEN
      SELECT id INTO approver_org_id
      FROM public.organizations
      WHERE id = source_org."parentOrganizationId";
    END IF;

    SELECT * INTO settings_row
    FROM public.department_settings
    WHERE "organizationId" = approver_org_id;

    route_serial_year := extract(
      year FROM coalesce(telegram_row."telegramDate", telegram_row."createdAt")
        AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus')
    )::integer;
    route_serial := public.allocate_organization_serial(
      approver_org_id,
      'outgoing',
      route_serial_year
    );

    route_serial_code := coalesce(nullif(settings_row."serialPrefix", ''), 'POL') || '-' ||
      to_char(
        coalesce(telegram_row."telegramDate", telegram_row."createdAt")
          AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus'),
        'YYYY-MM-DD'
      ) || '-' || lpad(route_serial::text, 5, '0');
  ELSE
    route_serial := route_row."routeSerialNumber";
    route_serial_code := route_row."routeSerialCode";
  END IF;

  UPDATE public.telegram_routes
  SET "approvalStatus" = CASE WHEN p_approved THEN 'approved' ELSE 'rejected' END,
      "approvedByUserId" = p_approver_user_id,
      "approvedAt" = now(),
      "approvalReason" = reason_value,
      "routeSerialNumber" = route_serial,
      "routeSerialCode" = route_serial_code,
      "routeSerialYear" = coalesce(route_serial_year, route_row."routeSerialYear")
  WHERE id = p_route_id
  RETURNING * INTO route_row;

  IF p_approved THEN
    UPDATE public.telegrams
    SET "currentOrganizationId" = route_row."toOrganizationId",
        status = 'forwarded',
        "workflowReason" = coalesce(route_row.note, "workflowReason"),
        "updatedAt" = now()
    WHERE id = route_row."telegramId";

    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.approved',
      telegram_row.status, 'forwarded', reason_value,
      jsonb_build_object(
        'routeId', route_row.id,
        'routeSerialCode', route_row."routeSerialCode",
        'approvedByUserId', p_approver_user_id,
        'fromOrganizationId', route_row."fromOrganizationId",
        'toOrganizationId', route_row."toOrganizationId"
      )::text
    );
  ELSE
    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.rejected',
      telegram_row.status, telegram_row.status, reason_value,
      jsonb_build_object('routeId', route_row.id, 'rejectedByUserId', p_approver_user_id)::text
    );
  END IF;

  RETURN route_row;
END;
$$;

),
        ''
      )::integer,
      extract(
        year FROM coalesce(telegram_date, NEW."createdAt", now())
          AT TIME ZONE coalesce(source_timezone, 'Asia/Damascus')
      )::integer
    );
  END IF;

  IF NEW."incomingSerialNumber" IS NULL THEN
    NEW."incomingSerialYear" := NULL;
  ELSE
    NEW."incomingSerialYear" := extract(
      year FROM coalesce(telegram_date, NEW."createdAt", now())
        AT TIME ZONE coalesce(destination_timezone, 'Asia/Damascus')
    )::integer;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS telegram_routes_set_organization_serial_year ON public.telegram_routes;
CREATE TRIGGER telegram_routes_set_organization_serial_year
BEFORE INSERT OR UPDATE OF
  "telegramId", "fromOrganizationId", "toOrganizationId",
  "routeSerialNumber", "incomingSerialNumber", "createdAt"
ON public.telegram_routes
FOR EACH ROW
EXECUTE FUNCTION public.set_route_organization_serial_year();

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_telegram_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."organizationSerialNumber" IS NOT NULL AND OLD."organizationSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear"
      AND "serialNumber" = OLD."organizationSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."organizationSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."organizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."organizationSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.reclaim_organization_serial_on_route_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF OLD."routeSerialNumber" IS NOT NULL AND OLD."routeSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = coalesce(OLD."routeSerialOrganizationId", OLD."fromOrganizationId")
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear"
      AND "serialNumber" = OLD."routeSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."routeSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."fromOrganizationId"
      AND direction = 'outgoing'
      AND "serialYear" = OLD."routeSerialYear";
  END IF;

  IF OLD."incomingSerialNumber" IS NOT NULL AND OLD."incomingSerialYear" IS NOT NULL THEN
    DELETE FROM public.organization_serial_reservations
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear"
      AND "serialNumber" = OLD."incomingSerialNumber";

    UPDATE public.organization_serial_counters
    SET "nextSerial" = least("nextSerial", OLD."incomingSerialNumber"),
        "updatedAt" = now()
    WHERE "organizationId" = OLD."toOrganizationId"
      AND direction = 'incoming'
      AND "serialYear" = OLD."incomingSerialYear";
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_direction IS NULL OR p_direction NOT IN ('outgoing', 'incoming') THEN
    RAISE EXCEPTION 'Invalid serial direction' USING ERRCODE = '22023';
  END IF;
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := CASE
    WHEN p_direction = 'incoming'
      THEN greatest(coalesce(settings_row."incomingSerialStart", settings_row."serialStart", 1), 1)
    ELSE greatest(coalesce(settings_row."serialStart", 1), 1)
  END;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, p_direction, p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO candidate
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  candidate := greatest(configured_start, coalesce(candidate, configured_start));

  IF p_direction = 'outgoing' THEN
    WITH used AS (
      SELECT "organizationSerialNumber"::bigint AS serial
      FROM public.telegrams
      WHERE "organizationId" = p_organization_id
        AND "organizationSerialYear" = p_serial_year
        AND "organizationSerialNumber" IS NOT NULL
        AND "organizationSerialNumber" >= candidate
      UNION
      SELECT "routeSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "fromOrganizationId" = p_organization_id
        AND "routeSerialYear" = p_serial_year
        AND "routeSerialNumber" IS NOT NULL
        AND "routeSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'outgoing'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  ELSE
    WITH used AS (
      SELECT "incomingSerialNumber"::bigint AS serial
      FROM public.telegram_routes
      WHERE "toOrganizationId" = p_organization_id
        AND "incomingSerialYear" = p_serial_year
        AND "incomingSerialNumber" IS NOT NULL
        AND "incomingSerialNumber" >= candidate
      UNION
      SELECT "serialNumber"::bigint AS serial
      FROM public.organization_serial_reservations
      WHERE "organizationId" = p_organization_id
        AND direction = 'incoming'
        AND "serialYear" = p_serial_year
        AND "serialNumber" >= candidate
    ),
    gaps AS (
      SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
      FROM used
    )
    SELECT CASE
      WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
      ELSE coalesce(
        (SELECT serial + 1 FROM gaps
         WHERE next_serial IS NULL OR next_serial > serial + 1
         ORDER BY serial LIMIT 1),
        candidate
      )
    END INTO candidate;
  END IF;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, p_direction, p_serial_year, candidate::integer);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = (candidate + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = p_direction
    AND "serialYear" = p_serial_year;

  RETURN candidate::integer;
END;
$$;

-- Backward-compatible wrapper: older callers receive the current year in the
-- organization's own timezone. Date-specific callers use the three-argument API.
CREATE OR REPLACE FUNCTION public.allocate_organization_serial(
  p_organization_id uuid,
  p_direction text
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.allocate_organization_serial(p_organization_id, p_direction, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  candidate bigint;
BEGIN
  IF p_serial_year IS NULL OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid serial year' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  SELECT greatest(configured_start, coalesce(counter."nextSerial", configured_start))::bigint
    INTO candidate
  FROM (SELECT 1) AS seed
  LEFT JOIN public.organization_serial_counters AS counter
    ON counter."organizationId" = p_organization_id
   AND counter.direction = 'outgoing'
   AND counter."serialYear" = p_serial_year;

  WITH used AS (
    SELECT "organizationSerialNumber"::bigint AS serial
    FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" IS NOT NULL
      AND "organizationSerialNumber" >= candidate
    UNION
    SELECT "routeSerialNumber"::bigint AS serial
    FROM public.telegram_routes
    WHERE "fromOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" IS NOT NULL
      AND "routeSerialNumber" >= candidate
    UNION
    SELECT "serialNumber"::bigint AS serial
    FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" >= candidate
  ),
  gaps AS (
    SELECT serial, lead(serial) OVER (ORDER BY serial) AS next_serial
    FROM used
  )
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM used WHERE serial = candidate) THEN candidate
    ELSE coalesce(
      (SELECT serial + 1 FROM gaps
       WHERE next_serial IS NULL OR next_serial > serial + 1
       ORDER BY serial LIMIT 1),
      candidate
    )
  END INTO candidate;

  IF candidate >= 2147483647 THEN
    RAISE EXCEPTION 'Organization serial number limit reached'
      USING ERRCODE = '22003';
  END IF;
  RETURN candidate::integer;
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_organization_outgoing_serial(
  p_organization_id uuid
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.preview_organization_outgoing_serial(p_organization_id, serial_year);
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer,
  p_serial_year integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  settings_row public.department_settings%ROWTYPE;
  configured_start bigint;
  next_serial bigint;
BEGIN
  IF p_serial_number IS NULL OR p_serial_year IS NULL OR p_serial_number < 1 OR p_serial_year < 1 OR p_serial_year > 9999 THEN
    RAISE EXCEPTION 'Invalid organization serial number or year'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO settings_row
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  configured_start := greatest(coalesce(settings_row."serialStart", 1), 1);
  IF p_serial_number < configured_start THEN
    RAISE EXCEPTION 'Telegram serial number is below the configured starting number'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.organization_serial_counters (
    "organizationId", direction, "serialYear", "nextSerial"
  ) VALUES (
    p_organization_id, 'outgoing', p_serial_year, configured_start::integer
  )
  ON CONFLICT ("organizationId", direction, "serialYear") DO NOTHING;

  SELECT "nextSerial"::bigint INTO next_serial
  FROM public.organization_serial_counters
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year
  FOR UPDATE;

  IF EXISTS (
    SELECT 1 FROM public.telegrams
    WHERE "organizationId" = p_organization_id
      AND "organizationSerialYear" = p_serial_year
      AND "organizationSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.telegram_routes
    WHERE "fromOrganizationId" = p_organization_id
      AND "routeSerialYear" = p_serial_year
      AND "routeSerialNumber" = p_serial_number
  ) OR EXISTS (
    SELECT 1 FROM public.organization_serial_reservations
    WHERE "organizationId" = p_organization_id
      AND direction = 'outgoing'
      AND "serialYear" = p_serial_year
      AND "serialNumber" = p_serial_number
  ) THEN
    RAISE EXCEPTION 'رقم البرقية مستخدم بالفعل لهذه الجهة'
      USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.organization_serial_reservations (
    "organizationId", direction, "serialYear", "serialNumber"
  ) VALUES (p_organization_id, 'outgoing', p_serial_year, p_serial_number);

  UPDATE public.organization_serial_counters
  SET "nextSerial" = greatest(next_serial, p_serial_number + 1)::integer,
      "updatedAt" = now()
  WHERE "organizationId" = p_organization_id
    AND direction = 'outgoing'
    AND "serialYear" = p_serial_year;

  RETURN p_serial_number;
END;
$$;

CREATE OR REPLACE FUNCTION public.reserve_organization_outgoing_serial(
  p_organization_id uuid,
  p_serial_number integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  organization_timezone text;
  serial_year integer;
BEGIN
  SELECT coalesce(nullif(timezone, ''), 'Asia/Damascus')
    INTO organization_timezone
  FROM public.department_settings
  WHERE "organizationId" = p_organization_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Organization settings not found';
  END IF;

  serial_year := extract(year FROM now() AT TIME ZONE organization_timezone)::integer;
  RETURN public.reserve_organization_outgoing_serial(
    p_organization_id, p_serial_number, serial_year
  );
END;
$$;

REVOKE ALL ON TABLE public.organization_serial_counters FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_counters TO service_role;
REVOKE ALL ON TABLE public.organization_serial_reservations FROM public, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.organization_serial_reservations TO service_role;

REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.allocate_organization_serial(uuid, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.allocate_organization_serial(uuid, text)
  TO service_role;

REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.preview_organization_outgoing_serial(uuid)
  TO service_role;

REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer, integer)
  TO service_role;
REVOKE ALL ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_organization_outgoing_serial(uuid, integer)
  TO service_role;

REVOKE ALL ON FUNCTION public.set_telegram_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.set_route_organization_serial_year()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.approve_telegram_route(integer, integer, boolean, text)
  TO service_role;

CREATE OR REPLACE FUNCTION public.approve_telegram_route(
  p_route_id integer,
  p_approver_user_id integer,
  p_approved boolean,
  p_reason text DEFAULT NULL
)
RETURNS public.telegram_routes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  route_row public.telegram_routes%ROWTYPE;
  telegram_row public.telegrams%ROWTYPE;
  source_org public.organizations%ROWTYPE;
  approver_org_id uuid;
  route_serial integer;
  route_serial_code varchar(48);
  route_serial_year integer;
  settings_row public.department_settings%ROWTYPE;
  reason_value text := nullif(trim(coalesce(p_reason, '')), '');
BEGIN
  SELECT * INTO route_row
  FROM public.telegram_routes
  WHERE id = p_route_id
  FOR UPDATE;

  IF NOT FOUND OR route_row."approvalStatus" <> 'pending' THEN
    RAISE EXCEPTION USING errcode = '22023', message = 'Route is not awaiting approval';
  END IF;

  SELECT * INTO telegram_row
  FROM public.telegrams
  WHERE id = route_row."telegramId"
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Telegram not found';
  END IF;

  SELECT * INTO source_org
  FROM public.organizations
  WHERE id = route_row."fromOrganizationId";

  IF NOT FOUND THEN
    RAISE EXCEPTION USING errcode = 'P0002', message = 'Source organization not found';
  END IF;

  SELECT membership."organizationId"
    INTO approver_org_id
  FROM public.organization_memberships AS membership
  WHERE membership."userId" = p_approver_user_id
    AND membership."isActive" = true
    AND membership.role IN ('system_admin', 'organization_admin', 'reviewer')
    AND membership."organizationId" = source_org."parentOrganizationId"
  LIMIT 1;

  IF NOT EXISTS (
    SELECT 1 FROM public.users AS user_row
    WHERE user_row.id = p_approver_user_id AND user_row.role = 'admin'
  ) AND approver_org_id IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '42501',
      message = 'Only the immediate higher authority may decide this route';
  END IF;

  IF NOT p_approved AND reason_value IS NULL THEN
    RAISE EXCEPTION USING
      errcode = '22023',
      message = 'A reason is required when rejecting a route';
  END IF;

  IF p_approved AND route_row."routeSerialNumber" IS NULL THEN
    IF approver_org_id IS NULL THEN
      SELECT id INTO approver_org_id
      FROM public.organizations
      WHERE id = source_org."parentOrganizationId";
    END IF;

    SELECT * INTO settings_row
    FROM public.department_settings
    WHERE "organizationId" = approver_org_id;

    route_serial_year := extract(
      year FROM coalesce(telegram_row."telegramDate", telegram_row."createdAt")
        AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus')
    )::integer;
    route_serial := public.allocate_organization_serial(
      approver_org_id,
      'outgoing',
      route_serial_year
    );

    route_serial_code := coalesce(nullif(settings_row."serialPrefix", ''), 'POL') || '-' ||
      to_char(
        coalesce(telegram_row."telegramDate", telegram_row."createdAt")
          AT TIME ZONE coalesce(nullif(settings_row.timezone, ''), 'Asia/Damascus'),
        'YYYY-MM-DD'
      ) || '-' || lpad(route_serial::text, 5, '0');
  ELSE
    route_serial := route_row."routeSerialNumber";
    route_serial_code := route_row."routeSerialCode";
  END IF;

  UPDATE public.telegram_routes
  SET "approvalStatus" = CASE WHEN p_approved THEN 'approved' ELSE 'rejected' END,
      "approvedByUserId" = p_approver_user_id,
      "approvedAt" = now(),
      "approvalReason" = reason_value,
      "routeSerialNumber" = route_serial,
      "routeSerialCode" = route_serial_code,
      "routeSerialYear" = coalesce(route_serial_year, route_row."routeSerialYear")
  WHERE id = p_route_id
  RETURNING * INTO route_row;

  IF p_approved THEN
    UPDATE public.telegrams
    SET "currentOrganizationId" = route_row."toOrganizationId",
        status = 'forwarded',
        "workflowReason" = coalesce(route_row.note, "workflowReason"),
        "updatedAt" = now()
    WHERE id = route_row."telegramId";

    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.approved',
      telegram_row.status, 'forwarded', reason_value,
      jsonb_build_object(
        'routeId', route_row.id,
        'routeSerialCode', route_row."routeSerialCode",
        'approvedByUserId', p_approver_user_id,
        'fromOrganizationId', route_row."fromOrganizationId",
        'toOrganizationId', route_row."toOrganizationId"
      )::text
    );
  ELSE
    INSERT INTO public.telegram_actions (
      "telegramId", "actorUserId", action, "fromStatus", "toStatus", reason, metadata
    ) VALUES (
      route_row."telegramId", p_approver_user_id, 'telegram.route.rejected',
      telegram_row.status, telegram_row.status, reason_value,
      jsonb_build_object('routeId', route_row.id, 'rejectedByUserId', p_approver_user_id)::text
    );
  END IF;

  RETURN route_row;
END;
$$;

