-- lead-router database schema
-- Runs automatically the first time Postgres starts with an empty data volume
-- (mounted into /docker-entrypoint-initdb.d by docker-compose.yml).
-- Fictional company: Lunadent, a dental clinic group with four locations.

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
              CHECK (event_type IN ('received', 'duplicate', 'qualified', 'sent_to_crm', 'assigned', 'notified', 'error')),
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
-- Sample data: Lunadent's four clinics (fictional people and addresses)
-- ---------------------------------------------------------------------------
INSERT INTO locations (name, city, coordinator_name, coordinator_email) VALUES
  ('Lunadent Madrid',    'Madrid',    'Laura Gómez',  'madrid@lunadent.example'),
  ('Lunadent Barcelona', 'Barcelona', 'Marc Puig',    'barcelona@lunadent.example'),
  ('Lunadent Valencia',  'Valencia',  'Carmen Ruiz',  'valencia@lunadent.example'),
  ('Lunadent Sevilla',   'Sevilla',   'Javier Ortiz', 'sevilla@lunadent.example');
