# Volley

Text-message campaigns for a business: load your contacts, write one message, and Volley sends it to
everyone on a list at a pace you set, in each person's own daytime, and never to anyone who asked to stop.
Replies land in a shared inbox.

Written in Elixir with Phoenix LiveView. Each running campaign is its own supervised process, and every
screen updates live as messages go out.

![A campaign while it is sending](docs/campaign-live.png)

| Overview | Contacts |
| --- | --- |
| ![Overview](docs/overview.png) | ![Contacts](docs/contacts.png) |

| Dark theme | On a phone |
| --- | --- |
| ![Overview in the dark theme](docs/overview-dark.png) | <img src="docs/campaign-phone.png" alt="A campaign on a phone" width="300"> |

## What it does

**Contacts**
- Import a CSV file or paste rows from a spreadsheet. Volley guesses which column is which, then shows what
  it will do before saving: how many are new, already known, repeated in the file, or cannot be texted, and why.
- Numbers are normalised to international form (`(415) 555-0123` and `+1 415 555 0123` are the same person),
  so nobody is imported twice.
- Lists, tags, search by name, company or number.

**Campaigns**
- A composer with merge fields (`{{first_name|there}}`), a live preview for a real contact, and a running
  count of characters and message parts. It warns when one curly quote or emoji would cut a part from 160
  characters to 70, when a merge field has no fallback, and when the message does not say how to opt out.
- Send now or schedule. A confirmation shows the audience, pace, sending hours and estimated cost first.
- A live report: sent, delivered, replied, failed and opted out; throughput for the last minute; why
  messages failed; and every recipient with their status.
- Pause, resume, cancel, and change the pace while it is sending.

**Rules it keeps**
- **Opt-outs are final.** STOP (or STOPALL, UNSUBSCRIBE, CANCEL, END, QUIT, OPTOUT, REVOKE) unsubscribes the sender at once
  and is answered once. They are skipped by every later campaign, including one already in progress, and
  cannot be texted from the inbox. START brings them back; HELP gets an answer.
- **Sending hours.** A campaign can be held to a daily window (9am to 8pm by default) in each recipient's
  own time zone. People outside it wait until their morning, daylight saving included.
- **A rate limit** per campaign, from 1 to 100 messages a second, kept by a token bucket.
- **One message each.** A unique index makes it impossible for a campaign to text the same person twice.
- **Restarts.** A campaign that was sending when the server stopped carries on when it starts again. A
  message that was in the carrier's hands at that moment is marked failed rather than sent a second time.

**Inbox**
- Conversations with everyone who wrote back, each reply credited to the campaign it answers, unread
  counts, and replies sent from the same number.

## Run it

You need Elixir 1.17 or newer.

```bash
mix setup
```

```bash
VOLLEY_DEMO=1 mix phx.server
```

Open http://localhost:4000. `VOLLEY_DEMO=1` fills an empty database with a sample outdoor shop: 1,480
contacts, four lists, a few finished campaigns and one that is sending while you watch. Leave it out to
start empty.

Out of the box there is **no carrier**: a built-in simulator stands in for one. It accepts messages, sends
delivery receipts a moment later, fails a few the way real networks do, and has a few people write back.
Nobody receives a text and nothing is charged. The sample phone numbers are in the 555-01xx range that is
reserved for fiction.

### Sending real texts

Volley has an adapter for Twilio. Start it with your own account's details:

```bash
TWILIO_ACCOUNT_SID=AC… TWILIO_AUTH_TOKEN=… TWILIO_FROM=+1… PUBLIC_URL=https://your-domain mix phx.server
```

`TWILIO_FROM` is a phone number or a messaging service id (`MG…`). `PUBLIC_URL` is where Twilio can reach
Volley; point the number's incoming-message webhook at `PUBLIC_URL/webhooks/twilio/inbound`. Delivery
receipts are requested per message. Both webhooks reject any request that does not carry a valid Twilio
signature.

### Other settings

| Variable | What it does |
| --- | --- |
| `VOLLEY_USER`, `VOLLEY_PASSWORD` | Puts the whole console behind a browser password prompt |
| `VOLLEY_DB` | Path of the SQLite database file (development; in production use `DATABASE_PATH`) |
| `PORT` | Port to listen on (4000) |

### Running it for real

The commands above run the development build. A production build needs a few more settings, and stops
with a message naming the one that is missing:

```bash
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod DATABASE_PATH=/var/lib/volley/volley.db SECRET_KEY_BASE=… PHX_HOST=sms.example.com mix phx.server
```

| Variable | What it does |
| --- | --- |
| `DATABASE_PATH` | Where the SQLite file lives. Required. The tables are created on first start |
| `SECRET_KEY_BASE` | Signs the session cookie and the live connection. Required. `mix phx.gen.secret` prints one; generate it once and keep it |
| `PHX_HOST` | The domain people open Volley on. The live pages only connect when it matches the address in the browser |

In production Volley redirects plain HTTP to HTTPS, except on `localhost`, so put it behind a proxy that
terminates TLS and sets `X-Forwarded-Proto`. Set `VOLLEY_USER` and `VOLLEY_PASSWORD` too: without them
the console is open to anyone who can reach it.

## How it is built

```
lib/volley/
  segments.ex       GSM-7 and UCS-2 counting, message parts
  phone.ex          normalising numbers to E.164
  template.ex       merge fields and fallbacks
  csv.ex            CSV reading: quotes, separators, byte-order mark
  quiet_hours.ex    "is it daytime for this person?" across time zones
  token_bucket.ex   the rate limit
  keywords.ex       STOP / START / HELP
  audience.ex       contacts, lists, import
  messaging.ex      sending, receipts, replies, opt-outs
  campaigns.ex      campaign lifecycle and reports
  campaigns/runner.ex      one process per sending campaign
  campaigns/scheduler.ex   starts scheduled campaigns, recovers after a restart
  carrier/          the carrier interface, the simulator, Twilio
lib/volley_web/live/       the console: overview, campaigns, contacts, inbox, settings
```

The first seven modules are plain functions with no database or process, which is where most of the tests
are. A runner claims a message by marking it `sending` before the carrier is called, so a crash can never
lead to a second send; the cost is that a message caught mid-flight is reported as failed even if the
carrier did take it.

## Tests

```bash
mix test
```

93 tests: part counting, phone numbers, templates, CSV, how numbers and times are written, sending hours
across daylight-saving changes, the token bucket, settings, import, opt-out and opt-in, receipts, retries,
the rate limit measured against the clock, pause, resume and cancel, recovery after a restart, scheduling,
the overview's numbers, the Twilio signature against Twilio's published examples, the Twilio adapter against
a stand-in server, the webhooks, and every page.

## Limits

- **The Twilio adapter has not been run against Twilio itself.** It is tested against a local stand-in for
  their API and against their documented signature examples, not with a live account.
- **One server, one SQLite file.** Campaign processes are not shared across machines, so this is not built
  to run as a cluster.
- **A message in flight during a crash is not retried.** It is marked failed, because sending a duplicate
  is worse. It may in fact have been delivered.
- **Phone numbers are checked for shape, not existence.** North American numbers get the full numbering-plan
  check; others are only checked for country code and length.
- **A person's time zone is whatever was imported**, or the workspace default. It is not worked out from the
  area code.
- **No user accounts or roles.** The optional password protects the whole console with one login.
- **Plain SMS only**: no pictures (MMS), no link shortening or click tracking.
- **Volley does not make a campaign lawful.** It enforces opt-outs and sending hours, but consent, sender
  registration (such as 10DLC in the US) and what you may say are your responsibility.

## Licence

MIT. See [LICENSE](LICENSE).
