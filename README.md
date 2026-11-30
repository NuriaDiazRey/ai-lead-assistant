# AI Lead Assistant

**An AI assistant that turns leads into booked appointments, connected to the tools a business already uses.** It collects leads from several channels, checks whether the business can serve them, answers their questions (prices, opening hours, financing) only with the company's own information, books the visit in a real free slot, and hands the lead to the CRM and the right person on the team.

Built with **n8n**, **PostgreSQL + pgvector**, **OpenAI**, **Cohere Rerank** and **HubSpot**.

> Demo company: **Lunadent**, a fictional dental clinic group with clinics in Madrid, Barcelona, Valencia and Sevilla. All data is synthetic.

![Demo: a lead asks about invisible orthodontics, gets the price, picks a clinic and a slot, and the visit is booked](docs/demo.gif)

*A real run of the demo page: the patient gets an orientative price, chooses Valencia and a slot, and the visit is booked. The right panel shows each step behind the scenes (quote, booking, HubSpot deal and meeting, coordinator notified). [Final screen in full size](docs/demo-booked.png).*

## What it does

1. **Collects leads from every channel** (website form, Meta Lead Ads, TikTok Lead Gen), normalizes them and stores them in PostgreSQL **without duplicates**, even when the same person writes from two channels.
2. **Pre-qualifies:** the assistant, *Luna*, first asks which clinic the person wants to be seen at, with quick-reply buttons. People who live where there is no clinic and cannot travel are closed politely, without bothering the team.
3. **Converses like a receptionist,** with memory and in the person's language. It asks only what matters for *that* case: for orthodontics, whether it is for them or a child; for implants, how many teeth; for whitening, whether there is a date (a wedding). Pain or a broken tooth is treated as an emergency.
4. **Gives orientative quotes** calculated from the clinic's price list (not by the model), with monthly financing: "an implant with crown from 1,240 €, about 104 €/month over 12 months".
5. **Answers from the company's knowledge, not from imagination:** opening hours, insurance, financing conditions and FAQs come from a RAG pipeline (hybrid search + rerank). If the answer is not there, it says the team will confirm.
6. **Books the visit:** it offers real free slots at the patient's clinic as buttons (the same day for emergencies) and books the one they pick. Double bookings are impossible by design.
7. **Hands off:** it scores the lead with explainable rules, creates the contact, the deal (stage *Appointment scheduled*) and the meeting in HubSpot, assigned to the clinic coordinator, and notifies the coordinator with a summary and the conversation. People who prefer a phone call are handed off without a booking.
8. **Is measured:** an end-to-end evaluation suite runs scripted conversations through the real webhooks and checks the outcome in the database.

## Architecture

```mermaid
flowchart LR
  subgraph Channels
    W[Website form] & M[Meta Lead Ads] & T[TikTok Lead Gen]
  end
  subgraph n8n
    I[Intake per channel<br/>map fields] --> S[Lead · Save<br/>normalize · de-duplicate]
    S --> F[Assistant · First message]
    C[Assistant · Conversation<br/>AI agent + memory]
    C -- tool --> K[Knowledge · Search<br/>hybrid search + rerank]
    C -- tool --> Q[Lead · Quote<br/>price list + financing]
    C -- tool --> SL[Lead · Slots<br/>free times per clinic]
    C -- tool --> H[Lead · Handoff<br/>book · score · CRM · notify]
    C -- tool --> D[Lead · Disqualify]
    E[System · Error handler]
  end
  subgraph PostgreSQL
    DB[(leads · events · chat memory<br/>prices · opening hours · appointments<br/>knowledge chunks + vectors<br/>notifications · errors)]
  end
  W & M & T --> I
  P[Patient chat] <--> C
  S & C & K & Q & SL & H & D & E --- DB
  H --> HS[HubSpot<br/>contact · deal · meeting]
  K --> CO[Cohere Rerank]
```

| Workflow | Role |
| --- | --- |
| `Intake · Web form / Meta Lead Ads / TikTok Lead Gen` | One small webhook per channel that only maps its payload to a common lead format, answers fast and starts the assistant without waiting |
| `Lead · Save` | Shared sub-workflow: normalizes (lowercase email, international phone), upserts the lead by email **or** phone and logs the raw payload |
| `Assistant · First message` | A single LLM call writes a personalised greeting (with the clinic buttons when the clinic is unknown) |
| `Assistant · Conversation` | `POST /webhook/chat`: an n8n AI Agent with the lead's known data in its system prompt, per-lead memory in Postgres and six tools |
| `Knowledge · Ingest` | Splits the Markdown knowledge base into chunks, embeds them and stores them with the model that produced them |
| `Knowledge · Search` | Tool `search_knowledge`: hybrid search in Postgres, Cohere rerank, every search logged |
| `Lead · Quote` | Tool `get_quote`: orientative price from the `treatments` table (× number of teeth when it applies) and the monthly amount with 12-month financing |
| `Lead · Slots` | Tool `find_slots`: free 30-minute slots from each clinic's opening hours minus booked visits (first visits on three different days; emergencies from 30 minutes from now) |
| `Lead · Handoff` | Tools `book_appointment` and `handoff`: books the slot, scoring rules, clinic routing, HubSpot contact, deal and meeting, coordinator notification |
| `Lead · Disqualify` | Tool `disqualify`: closes leads the business cannot serve, with a reason |
| `System · Error handler` | Every workflow reports its failures here; they are logged in `workflow_errors` |

## Design decisions

- **Postgres is the source of truth; the CRM is downstream.** Every lead, event and message is stored first. If HubSpot fails, nothing is lost: the error is logged, the lead stays qualified, and the assistant is told not to retry.
- **Normalize at the edge.** Each channel only translates its own payload; normalization, de-duplication and logging live in one shared sub-workflow. A new channel is a small mapping workflow.
- **AI only where it adds value.** The model converses, understands and decides *when* to hand off. *What happens* next is deterministic: scoring rules, clinic routing (a `locations` table, not the prompt) and CRM calls. A salesperson can see why a lead is "hot".
- **The goal is a booked visit, not a form filled in.** A clinic does not need a chatbot that asks "budget: low/medium/high"; it needs the patient in the chair. So the assistant answers the two real questions (*how much?* and *when?*) and books.
- **Numbers never come from the model.** Prices are calculated in SQL from a price table and free slots from opening hours and existing bookings. The model only chooses *which* tool to call and words the answer. A unique index on `(clinic, start time)` makes a double booking impossible even if two patients pick the same slot at the same moment; the assistant is then told to offer new times.
- **Guardrails in the data, not only in the prompt.** During testing the model sometimes found slots and booked one in the same turn, without letting the patient choose. A prompt rule reduced it but could not guarantee it, so the booking query now only accepts a time that was shown to the patient in an earlier message. If not, nothing is booked and the assistant is told to wait for the patient's choice.
- **Nothing the assistant writes is lost.** An agent can write, call a tool and write again in one turn; the chat returns everything written since the patient's message, not only the last part (that is how a price once disappeared from a reply).
- **Language is decided by the workflow.** With a Spanish prompt and Spanish tool results, the model drifted into Spanish with English speakers. A small word count on what the patient wrote now sets the language explicitly.
- **Availability lives in Postgres, the agenda in HubSpot.** Each booking is also created as a HubSpot meeting on the contact and the deal, assigned to the clinic coordinator (`locations.hubspot_owner_id`), so the team sees it in the CRM they already use.
- **Pre-qualify before qualifying.** Asking for the clinic first avoids wasting the patient's time and the team's. Disqualifications are stored with their reason, so you can measure demand where there is no clinic.
- **Hybrid search + rerank.** Vector search (pgvector) understands meaning ("I'm missing a molar" ≈ implants); full-text search catches exact terms ("Invisalign", "Sevilla"). Both lists are fused with Reciprocal Rank Fusion and the top 20 are reranked with Cohere; the assistant sees the top 5.
- **Each chunk records how it was made** (embedding model, dimensions, chunker). Vectors from different models are not comparable, so searches only compare chunks from the same model, and re-embedding never mixes them. Unchanged files are skipped by content hash.
- **Every search is logged** with its candidates (before rerank) and results (after rerank). That is how a real bug was found: the right chunk was retrieved but dropped by the reranker because it did not use the customer's words ("pagar a plazos"); the fix went into the document.
- **Tools, not free text, for actions.** Handoff and disqualification are agent tools backed by workflows, so every decision is recorded as an event and auditable.
- **Channel-agnostic assistant.** It receives `{lead_id, message}` and returns `{reply, buttons}`. Plugging in WhatsApp means adding a channel layer (where 4 options become a list message, since reply buttons allow 3), without touching the assistant.

## Data model

| Table | Purpose |
| --- | --- |
| `leads` | One row per person: contact data, qualification, score, priority, clinic, CRM ids, status (`booked` when a visit is booked, `assigned` when they asked for a call) |
| `lead_events` | History of each lead with the raw payload: `received`, `duplicate`, `quoted`, `qualified`, `disqualified`, `appointment_booked`, `sent_to_crm`, `assigned`, `notified`, `error` |
| `locations` | Clinics, addresses and coordinators (the routing rule) |
| `treatments` | Orientative price list: "from" price, unit (per tooth or per treatment), what it includes |
| `clinic_hours` | Opening hours of each clinic per weekday |
| `appointments` | Booked visits (first visit or emergency), with a unique index per clinic and start time |
| `chat_messages` | Conversation memory per lead |
| `kb_documents`, `kb_chunks` | Knowledge base: documents (with content hash) and chunks with embeddings, full-text vectors and the model that produced them |
| `kb_ingestion_runs`, `kb_retrievals` | Audit of each ingestion and each search |
| `notifications` | Messages for clinic coordinators |
| `workflow_errors` | Failures from any workflow |

## Evaluation

`eval/run_eval.py` runs 12 scripted scenarios through the real webhooks (real LLM, reranker and CRM) and checks the result in the database: final status, clinic routing, exactly one booking (of the right kind), quotes from the price list, a single handoff, CRM records, retrieval before and after rerank, language, emergency advice, no invented prices, no irrelevant questions (no "are you in pain?" for orthodontics), and reply latency. Patient turns can "tap" the buttons the assistant offers.

Latest run (30 Nov 2026, `gpt-5-mini`):

| Metric | Value |
| --- | --- |
| Scenarios passing every check | **12/12** |
| Individual checks passed | 93/93 |
| Expected knowledge chunk in the final top 5 (after rerank) | 1/1 |
| Assistant reply time, median / p95 | 8.6 s / 16.7 s |

Earlier runs are part of the story: the suite caught the assistant booking a slot before the patient chose one, a price lost between two messages of the same turn, and replies drifting into Spanish with an English speaker. Each fix is described under *Design decisions*.

Full report with every conversation: [`eval/results/latest.md`](eval/results/latest.md).

## Run it locally

**Requirements:** Docker Desktop, Python 3.10+, and your own API keys: OpenAI, Cohere (a free trial key works) and a HubSpot private app token (contacts and deals read/write scopes; meetings are created with the contacts scopes). Running the evaluation costs a few cents of API usage.

```bash
cp .env.example .env          # fill in the values (except N8N_API_KEY for now)
docker compose up -d          # n8n on http://localhost:5678, Postgres on localhost:5433
```

1. Open http://localhost:5678, create the owner account, then go to **Settings → n8n API**, create an API key and paste it into `.env` as `N8N_API_KEY`.
2. Import everything:
   ```bash
   python scripts/setup.py
   ```
   It creates the credentials from your `.env`, imports the workflows in dependency order, links them to each other, publishes them and loads the knowledge base.
3. Open the demo chat: `python -m http.server 8766 -d demo`, then http://localhost:8766. Click ⚙️ and paste your `WEBHOOK_SECRET`. Simulate a lead and talk to Luna; the right panel shows what happens behind the scenes.
4. Optional: send sample leads with `scripts/send-sample.ps1` or run the evaluation with `python eval/run_eval.py`.

## Project structure

```
db/init.sql            Database schema, sample clinics, prices and opening hours
db/migrations/         Changes for databases created with an earlier version
demo/                  Demo chat page with a "behind the scenes" panel
docker-compose.yml     n8n + PostgreSQL with pgvector
knowledge/             The clinic's documents for the RAG (Markdown)
prompts/               The assistant's system prompt
workflows/             Exported n8n workflows
samples/               Sample payloads for each channel
scripts/               Helper scripts (send sample leads)
eval/                  Evaluation scenarios, runner and latest report
```

## Limitations

- **Channels are simulated.** Meta and TikTok payloads are based on their lead formats but simplified; there is no signature verification or Graph API fetch. WhatsApp is not connected: a demo chat page stands in for it.
- **Coordinator notifications are stored, not emailed.**
- **Booking is simplified:** one 30-minute visit per slot and clinic (no per-dentist chairs), no cancellations or reschedules through the chat, and no reminders. The HubSpot meeting does not sync to an external calendar unless the coordinator connects one in HubSpot.
- **Prices are fictional and orientative;** the final quote is always given by the dentist.
- **The evaluation uses scripted patient turns**, not a simulated patient, and simple text checks rather than an LLM judge.
- **Latency:** replies that need a knowledge search take several seconds (agent + embeddings + rerank).
- **Knowledge base in Spanish only**; the assistant replies in the patient's language.
- Each evaluation run creates new deals in the connected HubSpot account.
