-- Booking and quotes: prices, clinic opening hours and appointments.
-- Also included in db/init.sql for fresh installs.

-- Statuses and events for the new flow
ALTER TABLE leads DROP CONSTRAINT IF EXISTS leads_status_check;
ALTER TABLE leads ADD CONSTRAINT leads_status_check
  CHECK (status IN ('new', 'qualified', 'not_qualified', 'needs_review', 'in_crm', 'assigned', 'booked'));

ALTER TABLE lead_events DROP CONSTRAINT IF EXISTS lead_events_event_type_check;
ALTER TABLE lead_events ADD CONSTRAINT lead_events_event_type_check
  CHECK (event_type IN ('received', 'duplicate', 'qualified', 'disqualified', 'quoted', 'appointment_booked',
                        'sent_to_crm', 'assigned', 'notified', 'error'));

-- Clinic address (for the booking confirmation) and the coordinator's HubSpot user (booked visits go to their agenda)
ALTER TABLE locations ADD COLUMN IF NOT EXISTS address TEXT;
ALTER TABLE locations ADD COLUMN IF NOT EXISTS hubspot_owner_id TEXT;
UPDATE locations SET address = CASE city
  WHEN 'Madrid'    THEN 'Calle de la Luna 12, 28004 Madrid'
  WHEN 'Barcelona' THEN 'Carrer de la Lluna 8, 08001 Barcelona'
  WHEN 'Valencia'  THEN 'Calle de la Paz 21, 46003 Valencia'
  WHEN 'Sevilla'   THEN 'Calle Feria 45, 41003 Sevilla' END
WHERE address IS NULL;

-- treatments: orientative prices. Quotes are calculated from this table, never by the model.
CREATE TABLE IF NOT EXISTS treatments (
  code           TEXT PRIMARY KEY,               -- e.g. implant
  name           TEXT NOT NULL,                  -- name shown to the patient
  unit           TEXT NOT NULL DEFAULT 'tratamiento',  -- pieza, arcada, tratamiento…
  from_price     NUMERIC(8, 2) NOT NULL,         -- "desde" price per unit, in euros
  includes       TEXT,                           -- what the price includes
  duration       TEXT,                           -- typical duration
  per_unit       BOOLEAN NOT NULL DEFAULT false  -- true if the price multiplies by the number of units
);

INSERT INTO treatments (code, name, unit, from_price, includes, duration, per_unit) VALUES
  ('implant',            'Implante dental con corona', 'pieza',       1240, 'Implante (desde 790 €), corona sobre implante (desde 450 €) y TAC dental', '3 a 6 meses', true),
  ('invisible_aligners', 'Ortodoncia invisible',       'tratamiento', 2400, 'Alineadores, estudio digital con escáner 3D y revisiones',                '6 a 18 meses', false),
  ('braces_metal',       'Ortodoncia con brackets metálicos', 'tratamiento', 1800, 'Brackets, revisiones y retenedor',                               '12 a 24 meses', false),
  ('braces_aesthetic',   'Ortodoncia con brackets estéticos', 'tratamiento', 2200, 'Brackets cerámicos, revisiones y retenedor',                     '12 a 24 meses', false),
  ('whitening',          'Blanqueamiento dental',      'tratamiento',  290, 'Sesión en clínica de unos 60 minutos',                                   '1 sesión', false),
  ('crown',              'Corona de zirconio',         'pieza',         390, 'Corona definitiva; funda provisional si hay prisa',                     '2 citas en unas 2 semanas', true),
  ('cleaning',           'Limpieza dental',            'sesión',         45, 'Higiene con ultrasonidos y pulido',                                     '30 a 40 minutos', false),
  ('first_visit',        'Primera visita y diagnóstico', 'visita',        0, 'Exploración, radiografía panorámica si hace falta y presupuesto por escrito', '30 minutos', false)
ON CONFLICT (code) DO NOTHING;

-- clinic_hours: when each clinic is open (1 = Monday … 6 = Saturday), Europe/Madrid time
CREATE TABLE IF NOT EXISTS clinic_hours (
  location_id  INTEGER NOT NULL REFERENCES locations (id),
  weekday      SMALLINT NOT NULL CHECK (weekday BETWEEN 1 AND 7),
  opens        TIME NOT NULL,
  closes       TIME NOT NULL,
  PRIMARY KEY (location_id, weekday)
);

INSERT INTO clinic_hours (location_id, weekday, opens, closes)
SELECT l.id, d.weekday, h.opens, h.closes
FROM locations l
JOIN (VALUES
  ('Madrid',    '09:00'::time, '21:00'::time, '10:00'::time, '14:00'::time),
  ('Barcelona', '09:00'::time, '20:00'::time, NULL, NULL),
  ('Valencia',  '09:30'::time, '20:30'::time, '10:00'::time, '14:00'::time),
  ('Sevilla',   '09:00'::time, '20:00'::time, NULL, NULL)
) AS src (city, wk_open, wk_close, sat_open, sat_close) ON src.city = l.city
CROSS JOIN LATERAL (
  SELECT g AS weekday, src.wk_open AS opens, src.wk_close AS closes FROM generate_series(1, 5) g
  UNION ALL
  SELECT 6, src.sat_open, src.sat_close WHERE src.sat_open IS NOT NULL
) AS h (weekday, opens, closes)
CROSS JOIN LATERAL (SELECT h.weekday) AS d (weekday)
ON CONFLICT DO NOTHING;

-- appointments: one row per booked visit. A clinic cannot have two visits at the same time.
CREATE TABLE IF NOT EXISTS appointments (
  id            BIGSERIAL PRIMARY KEY,
  lead_id       UUID NOT NULL REFERENCES leads (id) ON DELETE CASCADE,
  location_id   INTEGER NOT NULL REFERENCES locations (id),
  starts_at     TIMESTAMPTZ NOT NULL,
  duration_min  INTEGER NOT NULL DEFAULT 30,
  kind          TEXT NOT NULL DEFAULT 'first_visit' CHECK (kind IN ('first_visit', 'emergency')),
  status        TEXT NOT NULL DEFAULT 'booked' CHECK (status IN ('booked', 'cancelled')),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS appointments_slot_unique
  ON appointments (location_id, starts_at) WHERE status = 'booked';
