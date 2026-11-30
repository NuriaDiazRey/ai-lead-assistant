-- lead-router database schema
-- Runs automatically the first time Postgres starts with an empty data volume
-- (mounted into /docker-entrypoint-initdb.d by docker-compose.yml).
-- Fictional company: Lunadent, a dental clinic group with four locations.

-- pgvector: vector similarity search for the knowledge base (RAG)
CREATE EXTENSION IF NOT EXISTS vector;

-- ---------------------------------------------------------------------------
-- Shared helper: keep updated_at current on every UPDATE
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION set_updated_at() RETURNS trigger AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ---------------------------------------------------------------------------
-- locations: the clinics and who coordinates each one.
-- Routing rule lives here, not in a prompt: a new clinic is a new row.
-- ---------------------------------------------------------------------------
CREATE TABLE locations (
  id                 SERIAL PRIMARY KEY,
  name               TEXT NOT NULL UNIQUE,
  city               TEXT NOT NULL UNIQUE,
  coordinator_name   TEXT NOT NULL,
  coordinator_email  TEXT NOT NULL,
  address            TEXT,
  hubspot_owner_id   TEXT,              -- the coordinator's HubSpot user: booked visits go to their agenda
  active             BOOLEAN NOT NULL DEFAULT true
);

-- ---------------------------------------------------------------------------
-- leads: one row per person. The source of truth, even if the CRM fails.
-- ---------------------------------------------------------------------------
CREATE TABLE leads (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  full_name        TEXT,
  email            TEXT,                      -- stored lowercase
  phone            TEXT,                      -- stored in international format, e.g. +34600111222
  source_channel   TEXT NOT NULL,             -- channel of the FIRST contact: web, meta, tiktok, ...
  message          TEXT,                      -- what the person wrote, as written

  -- Filled in by the AI qualification step
  treatment        TEXT,                      -- e.g. implants, orthodontics, cleaning
  urgency          TEXT CHECK (urgency IN ('low', 'medium', 'high')),
  budget           TEXT CHECK (budget IN ('low', 'medium', 'high', 'unknown')),
  city             TEXT,
  language         TEXT,                      -- e.g. es, en
  score            SMALLINT CHECK (score BETWEEN 0 AND 100),
  reason           TEXT,                      -- short explanation of the score

  location_id      INTEGER REFERENCES locations (id),
  crm_contact_id   TEXT,                      -- HubSpot contact id once synced
  crm_deal_id      TEXT,                      -- HubSpot deal id once synced
  priority         TEXT CHECK (priority IN ('hot', 'warm', 'cold')),  -- from the score, by fixed rules

  status           TEXT NOT NULL DEFAULT 'new'
                   CHECK (status IN ('new', 'qualified', 'not_qualified', 'needs_review', 'in_crm', 'assigned')),

  times_seen       INTEGER NOT NULL DEFAULT 1,  -- how many times the same person has contacted us
  first_seen_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- A lead without any way to contact them is useless
  CONSTRAINT leads_has_contact CHECK (email IS NOT NULL OR phone IS NOT NULL)
);

-- No duplicates: the same email or the same phone can only exist once.
-- "WHERE ... IS NOT NULL" lets many leads have no email (or no phone).
CREATE UNIQUE INDEX leads_email_unique ON leads (lower(email)) WHERE email IS NOT NULL;
CREATE UNIQUE INDEX leads_phone_unique ON leads (phone)        WHERE phone IS NOT NULL;
CREATE INDEX leads_status_idx ON leads (status);

CREATE TRIGGER leads_set_updated_at
  BEFORE UPDATE ON leads
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------------------------------------------------------------------------
-- lead_events: everything that happens to a lead, in order, with the raw data.
-- Lets us debug and reprocess without asking the customer again.
-- ---------------------------------------------------------------------------
CREATE TABLE lead_events (
  id          BIGSERIAL PRIMARY KEY,
  lead_id     UUID NOT NULL REFERENCES leads (id) ON DELETE CASCADE,
  event_type  TEXT NOT NULL
              CHECK (event_type IN ('received', 'duplicate', 'qualified', 'disqualified', 'sent_to_crm', 'assigned', 'notified', 'error')),
  channel     TEXT,                           -- web, meta, tiktok, ... (for received/duplicate)
  payload     JSONB,                          -- the data exactly as it arrived / was produced
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX lead_events_lead_idx ON lead_events (lead_id, created_at);

-- ---------------------------------------------------------------------------
-- workflow_errors: failures are recorded, never silent, so they can be retried.
-- ---------------------------------------------------------------------------
CREATE TABLE workflow_errors (
  id             BIGSERIAL PRIMARY KEY,
  workflow_name  TEXT NOT NULL,
  node_name      TEXT,
  lead_id        UUID REFERENCES leads (id) ON DELETE SET NULL,
  error_message  TEXT NOT NULL,
  payload        JSONB,
  retry_count    INTEGER NOT NULL DEFAULT 0,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  resolved_at    TIMESTAMPTZ                  -- NULL while the error is still open
);

CREATE INDEX workflow_errors_open_idx ON workflow_errors (created_at) WHERE resolved_at IS NULL;

-- ---------------------------------------------------------------------------
-- chat_messages: the conversation between the assistant and each lead.
-- Used by n8n's Postgres Chat Memory (columns session_id + message), so the
-- assistant remembers what was said. session_id = the lead's id.
-- ---------------------------------------------------------------------------
CREATE TABLE chat_messages (
  id          SERIAL PRIMARY KEY,
  session_id  VARCHAR(255) NOT NULL,          -- lead id
  message     JSONB NOT NULL,                 -- { "type": "human" | "ai", "content": "..." }
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX chat_messages_session_idx ON chat_messages (session_id, id);

-- ---------------------------------------------------------------------------
-- notifications: the message sent to the clinic coordinator when a lead is handed off.
-- (Stored here; sending it by email is a later, optional step.)
-- ---------------------------------------------------------------------------
CREATE TABLE notifications (
  id           BIGSERIAL PRIMARY KEY,
  lead_id      UUID NOT NULL REFERENCES leads (id) ON DELETE CASCADE,
  location_id  INTEGER REFERENCES locations (id),
  channel      TEXT NOT NULL DEFAULT 'stored',   -- stored | email
  recipient    TEXT NOT NULL,
  subject      TEXT NOT NULL,
  body         TEXT NOT NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  sent_at      TIMESTAMPTZ                       -- NULL while it has not been delivered by email
);

-- ---------------------------------------------------------------------------
-- Knowledge base (RAG): Lunadent's documents, split into chunks with embeddings.
-- ---------------------------------------------------------------------------
CREATE TABLE kb_documents (
  id            SERIAL PRIMARY KEY,
  source_path   TEXT NOT NULL UNIQUE,         -- e.g. knowledge/treatments.md
  title         TEXT,
  content_hash  TEXT NOT NULL,                -- sha256 of the file: unchanged files are not re-embedded
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE kb_chunks (
  id               BIGSERIAL PRIMARY KEY,
  document_id      INTEGER NOT NULL REFERENCES kb_documents (id) ON DELETE CASCADE,
  chunk_index      INTEGER NOT NULL,
  heading_path     TEXT,                      -- e.g. "Tratamientos > Implantes"
  content          TEXT NOT NULL,
  token_count      INTEGER,                   -- approximate (characters / 4)
  embedding        vector(1536),
  -- How this chunk was produced. Vectors from different models are not comparable,
  -- so searches only compare chunks embedded with the same model.
  embedding_model  TEXT NOT NULL,             -- e.g. text-embedding-3-small
  embedding_dims   INTEGER NOT NULL,
  chunker          TEXT NOT NULL,             -- e.g. "markdown-headings v1 · max 400 · overlap 50"
  -- Keyword search (Spanish full-text), kept in sync automatically
  content_tsv      tsvector GENERATED ALWAYS AS
                   (to_tsvector('spanish', coalesce(heading_path, '') || ' ' || content)) STORED,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (document_id, chunk_index, embedding_model)
);

CREATE INDEX kb_chunks_embedding_idx ON kb_chunks USING hnsw (embedding vector_cosine_ops);
CREATE INDEX kb_chunks_tsv_idx ON kb_chunks USING gin (content_tsv);

-- One row per ingestion run: when, with which model, what changed
CREATE TABLE kb_ingestion_runs (
  id                 SERIAL PRIMARY KEY,
  started_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at        TIMESTAMPTZ,
  embedding_model    TEXT NOT NULL,
  chunker            TEXT NOT NULL,
  documents_seen     INTEGER,
  documents_changed  INTEGER,
  chunks_written     INTEGER,
  status             TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'success', 'error')),
  error              TEXT
);

-- One row per search: used to measure retrieval quality (phase 7)
CREATE TABLE kb_retrievals (
  id               BIGSERIAL PRIMARY KEY,
  lead_id          UUID REFERENCES leads (id) ON DELETE SET NULL,
  query            TEXT NOT NULL,
  embedding_model  TEXT NOT NULL,
  rerank_model     TEXT,
  candidates       JSONB,                     -- hybrid search results before rerank
  results          JSONB,                     -- final chunks after rerank, with scores
  latency_ms       INTEGER,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- Sample data: Lunadent's four clinics (fictional people and addresses)
-- ---------------------------------------------------------------------------
INSERT INTO locations (name, city, coordinator_name, coordinator_email, address) VALUES
  ('Lunadent Madrid',    'Madrid',    'Laura Gómez',  'madrid@lunadent.example',    'Calle de la Luna 12, 28004 Madrid'),
  ('Lunadent Barcelona', 'Barcelona', 'Marc Puig',    'barcelona@lunadent.example', 'Carrer de la Lluna 8, 08001 Barcelona'),
  ('Lunadent Valencia',  'Valencia',  'Carmen Ruiz',  'valencia@lunadent.example',  'Calle de la Paz 21, 46003 Valencia'),
  ('Lunadent Sevilla',   'Sevilla',   'Javier Ortiz', 'sevilla@lunadent.example',   'Calle Feria 45, 41003 Sevilla');

-- ===========================================================================
-- Booking and quotes (same as db/migrations/002_booking.sql)
-- ===========================================================================

-- Statuses and events for the new flow
ALTER TABLE leads DROP CONSTRAINT IF EXISTS leads_status_check;
ALTER TABLE leads ADD CONSTRAINT leads_status_check
  CHECK (status IN ('new', 'qualified', 'not_qualified', 'needs_review', 'in_crm', 'assigned', 'booked'));

ALTER TABLE lead_events DROP CONSTRAINT IF EXISTS lead_events_event_type_check;
ALTER TABLE lead_events ADD CONSTRAINT lead_events_event_type_check
  CHECK (event_type IN ('received', 'duplicate', 'qualified', 'disqualified', 'quoted', 'appointment_booked',
                        'sent_to_crm', 'assigned', 'notified', 'error'));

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
