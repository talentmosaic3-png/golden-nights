# Golden Nights

Year-end team awards: nominate, vote anonymously, big-screen reveal, printable certificates.
Static front end in `public/`, two serverless functions in `api/` (Vercel), data in Supabase, AI by Gemini.

## Setup

1. **Supabase**: create a project. SQL Editor: run `supabase/schema.sql`.
   Authentication -> Providers: turn on **Allow anonymous sign-ins** (people join with no account).
2. **AI**: either an OpenRouter key (`OPENROUTER_API_KEY`, serves Gemini models, default `google/gemini-4-hydrogen`) or a Google AI Studio key (`GEMINI_API_KEY`).
3. **Vercel**: import this folder as a project (Framework preset: *Other*, no build command, output directory `public`).
   Add environment variables (see `.env.example`): `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `OPENROUTER_API_KEY` (or `GEMINI_API_KEY`).
   Never put the Gemini key in front-end code or commit it.
4. Deploy, open the site, **Create my awards night**. Bookmark the host link (`?e=CODE#host=KEY`),
   it lets you take over as host from another device. Share the plain link (`?e=CODE`) with the team.

Local dev: `npm i -g vercel`, copy `.env.example` to `.env.local`, then `vercel dev`.

## How the rules are enforced

All writes except the host editing the event go through database functions (`supabase/schema.sql`):
no self-nominations or self-votes, one ballot per person, nominations only while open, votes only while voting is open.
The `votes` table has no voter column, so ballots are anonymous in storage; a separate `voted` tick prevents double voting.
Only the host can read votes. Honest limit: anyone with direct database admin access could correlate write timestamps.

## Notes
- AI calls require a valid Supabase session; consider adding rate limiting (e.g. Vercel firewall) before wide public use.
- Default model is `gemini-2.5-flash`; change with `GEMINI_MODEL` if Google renames it.
- Certificates: open one, then Print -> Save as PDF (landscape, background graphics on).
