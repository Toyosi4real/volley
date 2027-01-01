# Volley

Text-message campaigns for a business: load your contacts, write one message, and Volley sends it to
everyone on a list at a pace you set, in each person's own daytime, and never to anyone who asked to stop.
Replies land in an inbox. Each business signs up for an account of its own and sees only its own data.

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
- Import a CSV file or paste rows from a spreadsheet. Volley guesses which column is which, splits
  a single name column into first and last, then shows what
  it will do before saving: how many are new, already known, repeated in the file, or cannot be texted, and why.
- Numbers are normalised to international form (`(415) 555-0123` and `+1 415 555 0123` are the same person),
  so nobody is imported twice.
- Time zones are read as people write them (`America/Chicago`, `London`, `Pacific Time`, `EST`), and ones that cannot be
  made out are pointed out before the import, because sending hours depend on them.
- Lists, tags, search by name, company, tag or number, written any way (`07911 123456` finds `+447911123456`).
- Opt-outs come along: people a file marks as unsubscribed are opted out here too, and a do-not-text list
  from another service can be imported whole.
- Correct a contact's details, number and lists by hand. The number of someone who opted out cannot be edited,
  because the opt-out belongs to it.

**Campaigns**
- A composer with merge fields (`{{first_name|there}}`), a live preview for a real contact, and a running
  count of characters and message parts. It warns when one curly quote or emoji would cut a part from 160
  characters to 70, when a merge field has no fallback, and when the message does not say how to opt out.
- Drafts and scheduled campaigns can be edited until they start, and any campaign can be duplicated.
- Send now or schedule. A confirmation shows the audience, pace, sending hours and cost first. The
  cost is counted person by person, because a long name, or one with a letter such as Ł, can push a message
  into another part.
- A live report: sent, delivered, replied, failed and opted out (someone who only wrote STOP counts as opted
  out, not as a reply); throughput for the last minute; why
  messages failed; and every recipient with their status.
- Pause, resume, cancel, and change the pace while it is sending.
- Download a campaign's report, or the contacts a search finds, as CSV.

**A/B tests**
- Write two versions of a message, variant A and variant B. Volley sends each to its own small group, drawn at random from the list
  (20% of the list by default, half to each version), and holds everyone else back.
- It then waits for replies, for as long as you chose (an hour by default, counted from the last test
  message), and sends the version more people replied to, to everyone else.
- An opt-out is not a reply. Someone who writes STOP does not count in a version's favour, and each
  person counts once however many texts they send.
- A winner is named only when the gap is too wide to be luck: one that chance alone would produce less
  than 1 time in 20 (Fisher's exact test). Otherwise the page says "No clear winner" or "Too little data",
  shows the numbers, and does what you chose beforehand: sends version A, or waits for you to pick.
- The campaign page shows both versions side by side as it happens: sent, delivered, replied and opted
  out for each, the reply rate, a countdown to the decision, which version went to everyone else, and why
  in a sentence. You can end the wait early and choose yourself.

![An A/B test after the winner was sent](docs/ab-test.jpg)

**Rules it keeps**
- **Opt-outs are final.** STOP (or STOPALL, UNSUBSCRIBE, CANCEL, END, QUIT, OPTOUT, REVOKE, and the French ARRET that Canadian carriers require) unsubscribes the sender at once
  and is answered once. So does a keyword that is repeated or said politely ("STOP STOP", "please stop") and a
  plain request such as "stop texting me", "no more texts" or "remove me"; "please stop by on Friday" does not. They are skipped by every later campaign, including one already in progress, and
  cannot be texted from the inbox. START brings them back; HELP (or AIDE) gets an answer. Deleting the contact does not
  undo it: the number is remembered, so importing the same file again brings them back as opted out.
- **Sending hours.** A campaign can be held to a daily window (9am to 8pm by default) in each recipient's
  own time zone. People outside it wait until their morning, daylight saving included.
- **A rate limit** per campaign, from 1 to 100 messages a second, kept by a token bucket.
- **One message each.** A unique index makes it impossible for a campaign to text the same person twice.
- **Restarts.** A campaign that was sending when the server stopped carries on when it starts again. A
  message that was in the carrier's hands at that moment is marked failed rather than sent a second time,
  and corrected to delivered if the carrier's receipt says it arrived after all.
- **All of it holds during an A/B test.** The test groups and the winner go out at the campaign's pace and
  inside each person's sending hours; someone who opts out while held back is never texted; nobody gets
  both versions; and a test interrupted by a restart resumes with the same groups and the same deadline.

**Inbox**
- Conversations with everyone who wrote back, each reply credited to the campaign it answers, unread
  counts, and replies sent from the same number.
- Search by person or by anything said in a conversation.

**Accounts**
- Sign up with a business name, an email and a password, and you are in: there is no confirmation email.
- Contacts, lists, campaigns, conversations, opt-outs, settings and every figure belong to one account. So do the live
  updates, the downloads and the pace and sending hours of each campaign.
- The account page changes the name or the password, signs out every browser, and deletes the account with everything in it.

## Run it

You need Elixir 1.17 or newer.

```bash
mix setup
```

```bash
VOLLEY_DEMO=1 mix phx.server
```

Open http://localhost:4000 and press **Try the demo**. `VOLLEY_DEMO=1` adds that button and a demo account behind it
with a sample outdoor shop: 1,480 contacts, four lists, a few finished campaigns and one that is sending while you
watch. Everyone who opens the demo on a server shares it. Your own account, made with **Create an account**, starts
empty and stays separate. Leave `VOLLEY_DEMO` out to run without the demo.

Out of the box there is **no carrier**: a built-in simulator stands in for one. It accepts messages, sends
delivery receipts a moment later, fails a few the way real networks do, and has a few people write back.
Nobody receives a text and nothing is charged. The sample phone numbers are in the 555-01xx range that is
reserved for fiction.

In the simulator a message that asks a question draws more replies than one that does not, so an A/B test
has something to find. With no carrier connected the composer also offers a one-minute wait, which lets you
watch a whole test from the first message to the winner. The sample data includes one finished test.

### Accounts

**If you used Volley before it had accounts**, nothing is lost. On the first start the database is upgraded and everything
in it is set aside for the first person who signs up, who takes it over: contacts, lists, campaigns, replies, opt-outs and
settings. Until then nobody can see it, campaigns that were sending carry on, and replies are still taken in. So sign up
yourself before you let anyone else reach the server. A database that holds only the sample shop becomes the demo account
instead, and needs `VOLLEY_DEMO=1` to be seen. The upgrade cannot be undone, so copy the database file first.

**Security.** Passwords need at least 10 characters and are stored only as a salted PBKDF2-HMAC-SHA256 hash with 600,000
rounds. A browser stays signed in through a random token in a cookie that page scripts cannot read; the database has only
the token's hash, and it stops working 30 days after it was last used, on signing out, or when the password changes.
Repeated wrong passwords have to wait longer and longer, counted per email and per address.

**For whoever runs the server**, on the same machine and with the same environment variables:

```bash
mix volley.account list
mix volley.account password someone@example.com
mix volley.account carrier someone@example.com
```

`password` sets a new password, typed at a prompt, and signs the account out everywhere. `carrier` is explained below.

### Sending real texts

Volley has an adapter for Twilio. Start it with your own account's details:

```bash
TWILIO_ACCOUNT_SID=AC… TWILIO_AUTH_TOKEN=… TWILIO_FROM=+1… PUBLIC_URL=https://your-domain mix phx.server
```

`TWILIO_FROM` is a phone number or a messaging service id (`MG…`). `PUBLIC_URL` is where Twilio can reach
Volley; point the number's incoming-message webhook at `PUBLIC_URL/webhooks/twilio/inbound`. Delivery
receipts are requested per message. If Twilio
refuses the account itself (a wrong token, a suspended account) a running campaign pauses and says why, with
nobody marked as failed. With only some of the three `TWILIO_` variables set Volley does not
start, rather than quietly simulate. Both webhooks reject any request that does not carry a valid Twilio
signature.

The number is yours and every text on it costs you, so it serves **one account**: the one that took over the data from
before accounts, or on a new server the first to sign up. Replies to the number go to that account. Everyone else, the demo included, sends
through the simulator, and their settings page says so. `mix volley.account carrier EMAIL` moves the connection to another
account. No account can enter carrier details of its own.

### Other settings

| Variable | What it does |
| --- | --- |
| `VOLLEY_DEMO` | `1` adds the demo account and the button that opens it |
| `VOLLEY_USER`, `VOLLEY_PASSWORD` | Puts a browser password prompt in front of everything, the sign-up page included, so only people who know it can make an account |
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
terminates TLS and sets `X-Forwarded-Proto` and `X-Forwarded-For`. Anyone who can reach the sign-up page can make an
account. If that should not be everyone, set `VOLLEY_USER` and `VOLLEY_PASSWORD` too.

## How it is built

```
lib/volley/
  segments.ex       GSM-7 and UCS-2 counting, message parts
  phone.ex          normalising numbers to E.164
  template.ex       merge fields and fallbacks
  csv.ex            CSV reading and writing: quotes, separators, byte-order mark
  quiet_hours.ex    "is it daytime for this person?" across time zones
  token_bucket.ex   the rate limit
  keywords.ex       STOP / START / HELP
  ab_test.ex        A/B tests: group sizes, Fisher's exact test, the verdict in words
  accounts.ex       signing up and in, sessions, the account page's work
  accounts/         the password hash, the limit on tries, the scope that says whose data is meant
  repo.ex           the database, which refuses a query that does not say whose rows it wants
  events.ex         what open pages are told, per account
  audience.ex       contacts, lists, import
  messaging.ex      sending, receipts, replies, opt-outs
  campaigns.ex      campaign lifecycle and reports
  export.ex         contacts and reports as CSV
  campaigns/ab.ex          the steps of an A/B test: groups, wait, decision, release
  campaigns/runner.ex      one process per sending campaign
  campaigns/scheduler.ex   starts scheduled campaigns, recovers after a restart
  carrier/          the carrier interface, the simulator, Twilio
lib/volley_web/account_auth.ex   sign-in for pages, downloads and live connections
lib/volley_web/live/       the console: overview, campaigns, contacts, inbox, settings, account
```

The first eight modules are plain functions with no database or process, which is where most of the tests
are. A runner claims a message by marking it `sending` before the carrier is called, so a crash can never
lead to a second send; the cost is that a message caught mid-flight is reported as failed even if the
carrier did take it.

Accounts are kept apart in three places. Functions that look something up take the signed-in account's scope first. Under them, every
query on a table that holds an account's data must name the account or it raises an error, so a forgotten scope fails a
test instead of showing someone else's contacts. Under that, triggers in the database refuse a row with no account, and
one that ties two accounts together. Only the scheduler, and finding whose message a receipt is about, look across accounts.

An A/B test adds no second process. Everyone on the list gets a queued message at launch; the two test
groups carry their version, and the rest carry none and are passed over by the runner until the test is
decided. Where the test stands is a column on the campaign, and the decision rewrites the held messages
and releases them in one transaction, so a crash leaves the test either open or fully decided.

## Tests

```bash
mix test
```

290 tests: part counting, phone numbers, templates, CSV, how numbers and times are written, sending hours
across daylight-saving changes, the token bucket, settings, import, opt-out and opt-in, receipts, retries,
the rate limit measured against the clock, pause, resume and cancel, recovery after a restart, scheduling,
A/B tests (group sizes, Fisher's exact test against published values, a clear winner, a tie, too little
data, asking a person, and a pause, a restart and a cancel in the middle of a test), several writers at once on a real database file,
CSV downloads, the environment variables, the overview's numbers, signing up and in, sessions, the limit on tries, two accounts that try to reach each
other's data on every page and by every id, the upgrade of an older database, the Twilio signature against Twilio's published examples, the Twilio adapter against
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
- **One login per account.** There are no roles and no invitations: colleagues share the account's email and password.
- **No "forgot password" by email**, because Volley sends none, and emails are not checked to be real. Whoever runs the server
  can set a new password with `mix volley.account password EMAIL`.
- **One account per server sends real texts.** The others use the simulator, and accounts cannot bring their own Twilio details.
- **The limit on password tries is kept in memory**, so a restart clears it.
- **An A/B test compares two versions by replies only.** There are no clicks to count, and no third
  version. With small groups most tests end without a clear winner, and Volley says so rather than pick one.
- **The wait in an A/B test starts when the last test message has gone.** If some of the test group are
  outside their sending hours, that is their next morning.
- **Plain SMS only**: no pictures (MMS), no link shortening or click tracking.
- **Volley does not make a campaign lawful.** It enforces opt-outs and sending hours, but consent, sender
  registration (such as 10DLC in the US) and what you may say are your responsibility.

## Licence

MIT. See [LICENSE](LICENSE).
