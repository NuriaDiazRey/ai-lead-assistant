# AI Lead Assistant

An AI assistant **connected to your CRM**: it collects leads from several channels, stores them in PostgreSQL without duplicates, talks to each person to qualify them (answering with the company's own knowledge), and hands qualified leads off to the CRM and the right person on the team. Built with **n8n**, **PostgreSQL** and an LLM.

> Work in progress. Fictional company (Lunadent, a dental clinic group) and synthetic data only.

## Run it locally

Requirements: Docker Desktop.

```bash
cp .env.example .env      # then edit the values
docker compose up -d
```

Open n8n at http://localhost:5678.
