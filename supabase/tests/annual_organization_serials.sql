BEGIN;

SELECT plan(12);

CREATE TEMP TABLE annual_serial_test_context (
  organization_id uuid NOT NULL,
  destination_organization_id uuid NOT NULL,
  user_id integer
) ON COMMIT DROP;

WITH organization_rows AS (
  INSERT INTO public.organizations (code, name, type)
  VALUES
    ('PGTAP-ANNUAL-SERIAL', 'جهة اختبار الترقيم السنوي', 'department'),
    ('PGTAP-ANNUAL-SERIAL-DEST', 'جهة استقبال اختبار الترقيم السنوي', 'department')
  RETURNING id, code
), settings_rows AS (
  INSERT INTO public.department_settings (
    "configKey",
    "organizationId",
    "serialStart",
    "incomingSerialStart",
    "nextOutgoingSerial",
    "nextIncomingSerial",
    timezone
  )
  SELECT
    'pgtap-annual-serial-' || code,
    id,
    47000,
    53000,
    47000,
    53000,
    'Asia/Damascus'
  FROM organization_rows
  RETURNING "organizationId"
)
INSERT INTO annual_serial_test_context (
  organization_id,
  destination_organization_id
)
SELECT
  (SELECT id FROM organization_rows WHERE code = 'PGTAP-ANNUAL-SERIAL'),
  (SELECT id FROM organization_rows WHERE code = 'PGTAP-ANNUAL-SERIAL-DEST')
FROM settings_rows
LIMIT 1;

WITH test_user AS (
  INSERT INTO public.users (
    "authUserId", name, "loginMethod", "organizationId"
  )
  SELECT gen_random_uuid(), 'PGTAP Annual Serial', 'annual-serial-test', organization_id
  FROM annual_serial_test_context
  RETURNING id, "organizationId"
)
UPDATE annual_serial_test_context AS context
SET user_id = test_user.id
FROM test_user
WHERE context.organization_id = test_user."organizationId";

INSERT INTO public.telegrams (
  "serialNumber",
  "serialCode",
  "verificationToken",
  "telegramDate",
  "createdByUserId",
  "organizationId",
  "currentOrganizationId",
  "organizationSerialNumber",
  "organizationSerialCode",
  "creatorName",
  subject,
  recipient,
  body,
  classification,
  priority,
  category,
  status
)
SELECT
  coalesce((SELECT max("serialNumber") FROM public.telegrams), 0) + 100000,
  'PGTAP-ANNUAL-2025',
  gen_random_uuid(),
  '2025-06-15T12:00:00Z'::timestamptz,
  (SELECT user_id FROM annual_serial_test_context),
  organization_id,
  organization_id,
  47000,
  'PGTAP-ANNUAL-2025-47000',
  'اختبار pgTAP',
  'اختبار رقم سنوي',
  'جهة الاختبار',
  'محتوى اختبار الترقيم السنوي',
  'normal',
  'normal',
  'administrative',
  'draft'
FROM annual_serial_test_context;

INSERT INTO public.telegram_routes (
  "telegramId",
  "fromOrganizationId",
  "toOrganizationId",
  "forwardedByUserId",
  "routeSerialNumber",
  "routeSerialCode",
  "incomingSerialNumber",
  "incomingSerialCode"
)
SELECT
  telegram.id,
  context.organization_id,
  context.destination_organization_id,
  context.user_id,
  47010,
  'POL-2025-06-15-47010',
  53000,
  'PGTAP-INCOMING-2025-53000'
FROM annual_serial_test_context AS context
JOIN public.telegrams AS telegram
  ON telegram."serialCode" = 'PGTAP-ANNUAL-2025';

SELECT results_eq(
  $$ SELECT "incomingSerialYear"
     FROM public.telegram_routes
     WHERE "incomingSerialCode" = 'PGTAP-INCOMING-2025-53000' $$,
  $$ VALUES (2025::integer) $$,
  'route trigger derives incoming year from the original telegram date'
);

SELECT results_eq(
  $$ SELECT route."routeSerialOrganizationId"::text || ':' || route."routeSerialYear"::text
     FROM public.telegram_routes AS route
     WHERE route."routeSerialCode" = 'POL-2025-06-15-47010' $$,
  $$ SELECT organization_id::text || ':2025'
     FROM annual_serial_test_context $$,
  'outgoing route serial retains its issuing organization and official year'
);

SELECT results_eq(
  $$ SELECT public.allocate_organization_serial(
       (SELECT destination_organization_id FROM annual_serial_test_context), 'incoming', 2025
     ) $$,
  $$ VALUES (53001::integer) $$,
  'incoming allocator continues within the previous year'
);

SELECT results_eq(
  $$ SELECT public.allocate_organization_serial(
       (SELECT destination_organization_id FROM annual_serial_test_context), 'incoming', 2026
     ) $$,
  $$ VALUES (53000::integer) $$,
  'incoming numbering restarts independently in the new year'
);

SELECT results_eq(
  $$ SELECT public.allocate_organization_serial(
       (SELECT destination_organization_id FROM annual_serial_test_context), 'incoming', 2026
     ) $$,
  $$ VALUES (53001::integer) $$,
  'incoming allocator reserves the next number independently for each year'
);

SELECT results_eq(
  $$ SELECT public.allocate_organization_serial(
       (SELECT organization_id FROM annual_serial_test_context), 'outgoing', 2025
     ) $$,
  $$ VALUES (47001::integer) $$,
  'allocator continues after the prior-year number in that year'
);

SELECT results_eq(
  $$ SELECT public.allocate_organization_serial(
       (SELECT organization_id FROM annual_serial_test_context), 'outgoing', 2026
     ) $$,
  $$ VALUES (47000::integer) $$,
  'new calendar year restarts from the configured start'
);

SELECT results_eq(
  $$ SELECT public.allocate_organization_serial(
       (SELECT organization_id FROM annual_serial_test_context), 'outgoing', 2026
     ) $$,
  $$ VALUES (47001::integer) $$,
  'the year-specific cursor reserves numbers before telegram insertion'
);

INSERT INTO public.telegrams (
  "serialNumber",
  "serialCode",
  "verificationToken",
  "telegramDate",
  "createdByUserId",
  "organizationId",
  "currentOrganizationId",
  "organizationSerialNumber",
  "organizationSerialCode",
  "creatorName",
  subject,
  recipient,
  body,
  classification,
  priority,
  category,
  status
)
SELECT
  coalesce((SELECT max("serialNumber") FROM public.telegrams), 0) + 100000,
  'PGTAP-ANNUAL-2026',
  gen_random_uuid(),
  '2026-06-15T12:00:00Z'::timestamptz,
  (SELECT user_id FROM annual_serial_test_context),
  organization_id,
  organization_id,
  47000,
  'PGTAP-ANNUAL-2026-47000',
  'اختبار pgTAP',
  'اختبار تكرار الرقم عبر السنوات',
  'جهة الاختبار',
  'يسمح بإعادة استخدام الرقم في سنة مختلفة',
  'normal',
  'normal',
  'administrative',
  'draft'
FROM annual_serial_test_context;

SELECT results_eq(
  $$ SELECT "organizationSerialYear"
     FROM public.telegrams
     WHERE "serialCode" = 'PGTAP-ANNUAL-2026' $$,
  $$ VALUES (2026::integer) $$,
  'telegram trigger records the official year from telegramDate and organization timezone'
);

INSERT INTO public.telegrams (
  "serialNumber",
  "serialCode",
  "verificationToken",
  "telegramDate",
  "createdByUserId",
  "organizationId",
  "currentOrganizationId",
  "organizationSerialNumber",
  "organizationSerialCode",
  "creatorName",
  subject,
  recipient,
  body,
  classification,
  priority,
  category,
  status
)
SELECT
  coalesce((SELECT max("serialNumber") FROM public.telegrams), 0) + 100000,
  'PGTAP-ANNUAL-TIMEZONE-BOUNDARY',
  gen_random_uuid(),
  '2025-12-31T22:30:00Z'::timestamptz,
  (SELECT user_id FROM annual_serial_test_context),
  organization_id,
  organization_id,
  47020,
  'PGTAP-ANNUAL-TIMEZONE-47020',
  'اختبار pgTAP',
  'اختبار حدود السنة والمنطقة الزمنية',
  'جهة الاختبار',
  'تُحسب السنة وفق المنطقة الزمنية للجهة',
  'normal',
  'normal',
  'administrative',
  'draft'
FROM annual_serial_test_context;

SELECT results_eq(
  $$ SELECT "organizationSerialYear"
     FROM public.telegrams
     WHERE "serialCode" = 'PGTAP-ANNUAL-TIMEZONE-BOUNDARY' $$,
  $$ VALUES (2026::integer) $$,
  'telegram year follows the organization timezone at the calendar-year boundary'
);



SELECT results_eq(
  $$ SELECT public.allocate_organization_serial(
       (SELECT organization_id FROM annual_serial_test_context), 'outgoing', 2026
     ) $$,
  $$ VALUES (47002::integer) $$,
  'allocator skips both reserved and persisted numbers in the current year'
);

SELECT results_eq(
  $$ SELECT public.preview_organization_outgoing_serial(
       (SELECT organization_id FROM annual_serial_test_context), 2025
     ) $$,
  $$ VALUES (47002::integer) $$,
  'preview uses the selected year and does not inherit another year cursor'
);

SELECT * FROM finish();
ROLLBACK;
