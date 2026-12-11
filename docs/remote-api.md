# Mindmill remote API

The Mindmill app on a Mac can act as the server for Mindmill on a phone (Android and iPhone). Everything the phone does goes
through the Mac: the knowledge base, the tracker, sessions, meetings and voice. Turn it on in **Settings → Remote**.

## Connection

- One WebSocket over TLS: `wss://<host>:<port>/` (port 7878 unless changed).
- The Mac uses its own self-signed certificate. The phone **pins its SHA-256 fingerprint** (hex, lower case, of the
  certificate's DER bytes) from the pairing invite and refuses any other certificate. No certificate authority is
  involved, so it works on a LAN and over Tailscale alike.
- Hosts to try, in order, come in the invite: private LAN addresses, Tailscale addresses (100.64.0.0/10), the Mac's
  Tailscale MagicDNS name and its `.local` name. Try them in order with a short timeout; keep the one that answers.

## Pairing

The Mac shows a QR code (Settings → Remote → Show Pairing Code) holding:

```
kb://pair?v=1&hosts=192.168.1.5,100.101.2.3,mac.tail1234.ts.net&port=7878&fp=<sha256 hex>&code=123456&name=<Mac name>
```

The 6-digit code is valid for 10 minutes and for one phone. The phone connects and sends `pair`:

```json
{"id": "1", "method": "pair", "params": {"code": "123456", "name": "Pixel 9", "platform": "android"}}
```

The answer holds the device token, shown once. Store it in the phone's encrypted storage with the hosts, port and
fingerprint. Every later connection starts with `hello`:

```json
{"id": "1", "method": "hello", "params": {"token": "<device token>", "platform": "android"}}
```

`platform` (`android` or `ios`, optional on both) says what the phone can install. The Mac keeps it per phone and
sends deliveries for one platform only to phones of that platform; a phone that sends no `platform`
gets everything, as before.

`pair` fails with `bad_code` and a message to show when the Mac shows no code, the code has expired, or it is wrong.
After five wrong codes the code stops working and the Mac shows that pairing failed; the user shows a new code. The
Mac shows "<name> paired" with the `name` the phone sent, so send the device's model name ("Pixel 10").

Removing the phone in Settings → Remote closes its connection and invalidates the token (answer `unauthorized`:
pair again). Renaming it on the Mac changes nothing for the phone.

The Mac restarts its listener by itself when it fails (port in use, no network) and when the network changes, so a
connection can drop; reconnect with `hello` and a short backoff (1 s, 2 s, 5 s, then every 10 s) while the app is open.

## Starting Mindmill from the phone

When the user allows it on the Mac (Settings → General → In the Background, or the last onboarding step), a small
launcher on the Mac starts Mindmill when a paired phone asks, even after Mindmill was quit. It runs only while the
Mac is awake and the user is logged in. `hello` says whether it is on: `launcher{port}` (the WebSocket port + 1,
7879 by default), or null when it is off; keep the last value per Mac, and forget it on null.

When the phone can't reach the Mac and has a launcher port, offer "Start Mindmill on <Mac name>". Asking is plain
TCP to the same hosts as the WebSocket (in the same order, a short timeout each), one line each way, UTF-8, ending
in `\n`:

1. Mac: `MINDMILL <version> <nonce>` (`version` 1 or 2; `nonce` 32 hex characters, new for every connection).
2. Phone, within 10 seconds: `START <proof>`, where `proof` = SHA-256 in lower-case hex of `tokenHash + nonce`,
   and `tokenHash` = SHA-256 in lower-case hex of the device token (both as UTF-8 text, joined without a space).
   The token itself never goes over this connection. A version 2 launcher also takes `RESTART <proof>`.
3. Mac: `OK started` (Mindmill is starting, in the background), `OK running` (it was running already, after
   `START`), `OK restarted` (after `RESTART`: the running Mindmill was stopped and started again) or `NO` (not a
   paired phone, the launcher is off, or a version 1 launcher was asked to restart). Then it closes.

After `OK`, connect as usual with the backoff above; Mindmill needs a few seconds to start. Nothing answering on the
launcher port means it is off, the Mac sleeps or it can't be reached: say so in the layout, never as a toast.

## Restarting Mindmill from the phone

When Mindmill on the Mac misbehaves (a build that never ends, testing that keeps failing until Mindmill is
restarted, a Mac that stops answering), the phone can restart it. Offer "Restart Mindmill on <Mac name>" under
Test's troubleshooting and wherever the Mac doesn't answer.

1. Connected and answering: `app.restart`. The answer comes first; then Mindmill quits and opens again by itself
   within a few seconds (in the background, as it was). Treat the dropped connection like an instance switch:
   "Restarting…", reconnect with the backoff, give up after a minute.
2. Not connected, or `app.restart` gets no answer within 8 seconds (Mindmill hangs): when `hello` gave a
   `launcher`, ask it with `RESTART <proof>` as above. It stops Mindmill (forcing it after 10 seconds) and starts
   it again. Only a version 2 launcher can; with version 1, say to restart Mindmill on the Mac.

| Method | Params | Result |
|---|---|---|
| `app.restart` | `force?` | `restarting` (true: it restarts once this answer is out). False with `reason` when the Mac has unsaved changes (an entry being edited): show `reason` and offer "Restart anyway", which sends `force: true` and loses those changes. Sessions that are working stop, as when Mindmill quits; they carry on when sent a message |

## Pairing over Tailscale without a QR code

Bonjour doesn't cross Tailscale. While the Mac shows a pairing code, it sends every phone online on its tailnet
(`tailscale status`, OS android or iOS) one JSON line on TCP port 7879, every few seconds:
`{"v":1,"kind":"mindmill.pair","name","owner","hosts":[…],"port","fp","expiresIn"}`. It carries no code. A phone with
Mindmill open listens on 7879, takes lines only from Tailscale addresses (100.64.0.0/10, fd7a:115c:a1e0::/48), lists
the Mac on its pairing screen until `expiresIn` runs out, and answers one line: `{"ok":true,"device":"<phone name>"}`.
The user taps the Mac and types the code; `pair` then works as with a scanned invite.

## Other people's Mindmills

Besides the owner's own phones, other people's Mindmills (a Mac, a phone) can connect to see and use the factories
the owner shares with them. No outside account is involved: each person's Mindmill makes a **key pair** once
(P-256, kept in the device's own key store where it has one) and goes by a name and an email the person sets. A
Mindmill trusts a key because its owner **allowed** it, it came with an **invite**, or it is on a **team list** in
one of the owner's project repositories. Turn it on in **Settings → Network** (the owner's Mindmill also needs
remote access on).

### Finding a Mindmill

- **Nearby:** a Mindmill that takes others announces itself with Bonjour as `_mindmill._tcp` (the machine's name),
  with TXT `v=1`, `fp` (the certificate fingerprint to pin), `owner` (the owner's name), `key` (the first 16 hex of
  the owner's key id) and `joining` (`ask`, `teamOrAsk`, `teamOnly`, `anyone`). List them as "Nearby Mindmills",
  with the owner's name. Connect to the service's address and port as usual; pin `fp`.
- **Invite link:** `mindmill://join?v=1&hosts=…&port=7878&fp=<sha256 hex>&invite=<code>&name=<machine>&owner=<name>`,
  sent any way the owner likes. Hosts are tried as in the pairing invite, so it also works over Tailscale.

### Joining

A guest never pairs and never gets a token. On every connection:

1. `join.challenge` → `nonce`, `name` (the machine), `owner{name, email, words}`, `joining` (false: it takes nobody).
2. `join` with `person{name, email, key}` (`key`: the public key as SubjectPublicKeyInfo DER, base64), `device`
   (the device's name), `platform` (`mac`, `android`, `ios`, `windows`), `invite?` (the code from a link) and
   `signature`: the DER ECDSA (SHA-256) signature, base64, of the UTF-8 text
   `mindmill-join-v1\n<nonce>\n<fingerprint>`, where `fingerprint` is the certificate the guest **saw**, lower case.
   A signature for another certificate fails with `unauthorized`.

The answer's `status`:

- `admitted`: in. With `name`, `version`, `owner{name, email, words}` and `you{owner, name, email, via (approved/
  invite/team/open), words}`. `you.owner` is true when the owner marked this key as their own (their other
  computer): it may then call every method, as a paired phone does.
- `pending`: the owner decides; keep the connection open. Show `message`, which holds `words`: four words from the
  guest's key that the owner sees too, to compare. The owner's answer comes as the event `join.decided` (`status`
  `admitted` with the same fields, or `denied` with `message`, after which the connection closes).
- `denied`: show `message` (blocked, this Mindmill takes nobody, or only its teams).

**Show who runs what.** Everything from a guest connection runs on someone else's computer: say so on every screen
("Runs on Anna's MacBook · you're an Operator"). `hello` on the owner's own phones has `owner{name, email, words}`
and `you{owner: true}`.

### What a guest may do

Per factory, the owner sets a **visibility**: `private` (only the people its rules name) or `network` (listed for
everyone who may connect, with the owner's defaults on top), and **rules**: who (`person` by key id, `email`, `team`
of a project, `trusted`: everyone allowed, invited or on a team list, or `everyone`) and **permissions**:

| Permission | Lets them |
|---|---|
| `see` | See it in the list |
| `view` | Its board, status and settings, and its sessions' transcripts |
| `answer` | Answer its questions; reply to its sessions |
| `control` | Start, pause, resume and stop it; put items back or skip them |
| `edit` | Change the settings the owner allows (`editable`) |
| `couple` | Couple it with a factory of their own (see [Coupling factories](#coupling-factories)) |

Roles are presets: `listed` (see), `viewer` (+view), `operator` (+answer, control), `editor` (+edit), `partner`
(+couple). An email only counts for someone the owner trusts. With nothing set for a factory, it is private.

A guest may call only these; anything else fails with **`forbidden`** (and a factory they can't see looks like
`not_found`):

| Method | Needs | Result |
|---|---|---|
| `hello` / `state` | | as the `admitted` answer |
| `factories.shared` | | `factories[]`: `id, name, status, running, owner{}, can[]` (their permissions), `scopes[]` (`id, title`: the scopes it works in), plus what `factories.status` gives when they may `view` |
| `factory.config.get` | `view` | as for the owner, plus `can[]`, `editable[]` (the rule keys they may change) and `owner{}`; `options.scopes` only the factory's own |
| `factory.config.save` | `edit` | `id`, `rules{}` with only `editable` keys (others: `forbidden`); the name can't change |
| `action.run` | per action | `factories.status` (see; only theirs), `factory.board`, `factory.get` (view), `factory.answer`, `factory.question.skip` (answer), `factory.start`/`pause`/`resume`/`stop`/`item.requeue`/`item.skip` (control), `factory.update`, `factory.settings` (edit, editable keys only). `params.factory` must be the factory's id |
| `action.confirm` / `action.cancel` | | only tokens this connection got |
| `session.get` | `view` | a session one of their factories works in |
| `session.send` | `answer` | `id`, `text` |
| `factory.couple` | `couple` | `factory` (theirs), `partnerFactory` (the guest's own factory id), `partnerName`, `items[]` (work items the guest's factory works on now). Send it again at least every 15 minutes while coupled: the owner's factory leaves those items alone until a claim is that old. `coupled: true` |
| `factory.uncouple` | `couple` | `factory`, `partnerFactory`. `coupled: false` |

Events a guest gets: `factory.changed` (factories they can see), `factories.changed` (what they may see or do
changed: ask `factories.shared` again) and `join.decided`. Never the owner's other events, and no pushes.
The owner's own Mindmill on another computer (marked "It's me") may call every method a phone may, and gets the
events phones get for every platform (Macs from 2026-12-03 on; earlier ones send it none, so it asks again now and then).
What a guest does to a factory goes into its history with their name and device.

### Coupling factories

Two factories on the same project, on different people's Mindmills, can work side by side. The guest couples one
of their own factories with a factory where they have `couple`, and sets, on their side:

- **Their tags:** items with these tags are the partner's; the guest's factory never takes them.
- **My tags** (optional): the guest's factory only takes items with one of these.
- **Waits:** "items tagged `ui` wait for `api`": such an item isn't started while an open item tagged `api` is
  left in the tracker.

Once a minute the guest's Mindmill reads the partner's board (`factory.board`) and leaves alone what it works on,
waits for or has in review, and sends `factory.couple` with what its own factory works on, so the owner's factory
leaves those alone too. A Mac shows both: "Works beside Anna's “API”" and "#12 waits for #8".

### The guest's Mindmill (Mac)

Build → Other Mindmills lists Mindmills found nearby and those joined before, each with its owner and whether it
is connected; under each, the factories it shares with you and your role. A shared factory shows "Runs on <machine>
· <owner>'s · you're an Operator", its board and questions, and only the buttons the owner allows (Start, Pause,
Stop, Settings… with only the editable settings). `mindmill://join` links open there. It reconnects by itself, and
asks again only if the owner removed it.

### The owner's side

The owner's paired phones (never guests) manage it:

| Method | Params | Result |
|---|---|---|
| `network.get` | | `owner{}`, `settings{joining, advertise, defaults[] (rules), editable[]}`, `joiningChoices[]{id, title}`, `people[]{id, name, email, status (approved/owner/blocked), via, devices[], words, teams[], connected[], lastSeen}`, `requests[]{id, name, email, device, words, at, waiting, teams[]}`, `invites[]{code, note, expires, usesLeft, link}`, `teams[]{project, title, members, you}` |
| `network.save` | any of `joining`, `advertise`, `defaults[]`, `editable[]`, `name`, `email` (the owner's own) | as `network.get` |
| `network.nearby` | `refresh?` (ask the tailnet again now) | `mindmills[]{id, name, owner, hosts[], port, fingerprint, takesOthers (bool or null), via (nearby/tailscale)}`: other Mindmills this Mac can reach. Bonjour doesn't cross Tailscale, so the Mac also asks each computer online on its tailnet (`tailscale status`) on port 7878: the certificate it shows and its `join.challenge`, without joining. Kept for 30 s; announced ones without an address are left out. Also `computers[]{name, hosts[]}`: the tailnet's computers, which the phone keeps and asks itself when no Mac is connected |
| `network.decide` | `request`, `decision` (`allow`, `owner`, `deny`, `block`) | `done` |
| `network.person` | `id`, `status` or `forget: true` | `done` |
| `network.suggest` | `query`, `limit?` | `people[]{name, email, source (joined/team/ado/…), who}`: people to name in a rule while typing; `who` is the rule audience to use |
| `network.invite` | `note?`, `factories?{<id>: role}`, `days?` (7), `uses?` (1) | `code`, `link`, `expires` |
| `network.invite.revoke` | `code` | `done` |
| `factory.sharing.get` | `id` | `sharing{visibility, rules[]{id, who{kind, value?}, permissions[]}, editable?}`, `people[]`, `connected[]{id, name, device}`, `editableChoices[]{key, title}`, `roles[]{id, title, summary, permissions[]}` |
| `factory.sharing.save` | `id`, `sharing{}` | as `factory.sharing.get` |

`network.changed` tells the owner's phones that people, requests or connections changed; a push says when someone
asks to join while the phone isn't connected (`route: "network"`).

**Team lists** are `knowledgebase/mindmill-team.json` in a project's repository:
`{"members": [{"name", "email", "key"}]}`. Whoever can push to the repository can add themselves (Mindmill's Settings
→ Network → Team lists → Add Me), so the repository's own access decides who the team is. Never put anything else
in it.

## Messages

JSON text frames, one message each:

| Kind | Shape |
|---|---|
| Request (phone → Mac) | `{"id": "<unique>", "method": "<name>", "params": {...}}` |
| Answer | `{"id": "<same>", "result": {...}}` |
| Failure | `{"id": "<same>", "error": {"code": "...", "message": "<for the user>"}}` |
| Event (Mac → phone) | `{"event": "<name>", "data": {...}}` |

Error codes: `unauthorized`, `bad_code`, `bad_params`, `not_found`, `forbidden` (someone else's Mindmill asked for
something its owner doesn't share; show the message), `unknown_method` (the Mac's Mindmill is older than
the phone's), `unavailable` (the machine can't do it: a feature its platform doesn't have yet, such as meetings on a
Windows PC; show the message), `failed`.

Binary frames carry audio, screenshots and files: a 4-byte big-endian header length, a JSON header, then the
payload. Headers:

| Kind | Header | Payload |
|---|---|---|
| Meeting screenshot (phone → Mac) | `{"kind": "screen", "meeting": "<id>", "format": "jpeg", "seq": n}` | JPEG |
| Voice audio in (phone → Mac, API engine) | `{"kind": "voice", "conversation": "<id>", "format": "pcm16k", "seq": n}` | 16 kHz mono 16-bit little-endian PCM, ~40 ms per frame. `format` may also be `pcm24k` (24 kHz, what the Windows shell sends); the engine resamples by the header, and a frame without `format` is `pcm16k` |
| Voice audio out (Mac → phone, API engine) | `{"kind": "voice", "conversation": "<id>", "format": "pcm24k", "seq": n}` | 24 kHz mono 16-bit little-endian PCM |
| Meeting audio (desktop shell → engine) | `{"kind": "audio", "source": "system"/"microphone", "format": "pcm16k", "seq": n}` | 16 kHz mono 16-bit PCM of the computer's sound, for meeting transcription where the machine's own recognition can't listen to it (Windows); see engine-host.md |
| File chunk (Mac → phone) | `{"kind": "file", "delivery": "<id>", "seq": n, "last": true/false}` (`seq` starts at 0) | up to 256 KB of the file |

## Methods

| Method | Params | Result |
|---|---|---|
| `hello` | `token` | `name`, `version`, `brain` (the AI's name: Claude, Codex…), `scope` (the Mac's current scope), `scopes[]` (`id, title, project, projectTitle, wide`, in the Mac's order, grouped by project), `sections[]`, `instance{id, name}` (the Mindmill instance open on the Mac; see [Instances](#instances)), `launcher` (`{port}` or null; see [Starting Mindmill from the phone](#starting-mindmill-from-the-phone)), `features[]` (what this Mac can do that older ones couldn't: `liveVoiceTranscript` — live voice writes what is said into the session; `queue` — messages sent while a session works wait and go together; `senders` — items say who sent them; `testStop` — `test.stop` and `test.repair`; `restart` — `app.restart`; `dismissQuestion` — `session.dismissQuestion`; `archiveAsk` — `asksArchive` and `session.archiveAnswer`; `cancelMessage` — `canTakeBack` and `session.cancelMessage`; missing on Macs before 2026-12-03), `owner{name, email, words}` and `you{owner: true}` (see [Other people's Mindmills](#other-peoples-mindmills)) |
| `state` | | same as `hello` |
| `entries.list` | `scope`, `section`, `query?`, `tags?[]`, `limit?` | `entries[]`: `id, section, scope, title, date, summary, tags[], fields{status, kind, owner, due, waiting_on, start, end, work_item, raised_in, proposed_by, reason}` |
| `entries.search` | `query`, `scope?` | `entries[]` |
| `entry.get` | `id` | `id`, `frontmatter{}` (strings or string lists), `body` (Markdown), `extra{linked[]}` for facts |
| `entry.save` | `id`, `frontmatter{}` (only keys to change; `null` or `""` removes), `body?` | `saved` |
| `entry.new` | `scope`, `section`, `title`, `summary?`, `tags?[]`, `fields?{}`, `body?` | `id` |
| `inbox.approve` / `inbox.reject` | `ids[]` | `done` |
| `facts.proposed` | `scope` | `entries[]` |
| `facts.pending` | | `entries[]{id, title, scope, kind (new/change), text, reason?, question?, updates? (the fact a change is for), updatesTitle?, proposedBy?}`: every fact waiting for the user's yes, in every scope, newest first; a place of its own beside "Need you". Mac 2026-12-09 and later; older Macs answer `unknown_method` (use `facts.proposed` per scope) |
| `facts.decide` | `id`, `decision` (`approve`/`decline`) | `done`, `message`: a new fact is added or dropped; a change is made to the fact, or the fact is kept as it was |
| `tracker.items` | `scope`, `mine?` | `me`, `items[]` (as the app's backlog: id, type, title, state, stage, sprint, assignee, tags…) |
| `sessions.list` | `scope?`, `archived?` (true includes archived ones) | `sessions[]`: `id, title, space (plan/build), role (solo/lead/member/overseer, or assistant for the assistant session), scope, state, busy, updated, count, needsYou, archived, lead? (a member's lead session id: show it under that lead), kind?, kindTitle?, origin?, link?, waitsFor?, factory?{id, name, workItem}, aboutFactory?{id, name}, asks?{question, options[]}` (asks: a question it put to the overview session, answered with `session.send`; aboutFactory: a session the user started about a software factory, `session.new` `factory`: list it under that factory in Build's Software factories section, not with its scope's sessions), `limitStopped?` (true: a usage limit stopped it; it carries on by itself), `resumesAt?` (Unix seconds, while the limit holds), `landing?` (Build sessions whose code was looked up: where it is, as on [factory board](#factory-board) cards: `{state, title, detail, main, inMain, branch?, pr?, …}`), `prOutcome?` (Build: its pull request merged or closed; see [Merged and closed pull requests](#merged-and-closed-pull-requests)), `keeping?` (undecided/saved/incognito; see `session.keeping`), `ask?` (see [Asking and incognito](#asking-and-incognito)), `queued?` (messages waiting for the turn running now), `offersArchive` (Build: its work is done and it waits for the user to archive it or keep it open; mark the row "Needs you" like `needsYou`. Missing on older Macs); see [Plan sessions](#plan-sessions) |
| `session.get` | `id`, `since?` (items already seen) | `session` (with `queued`: messages that wait for the turn running now; see [Session replies on the phone](#session-replies-on-the-phone)), `items[]` (`role`: user/assistant/error/status/tool/limit, `limit` being where a usage limit stopped it, once, with when it carries on; `text`, `at?`: ISO 8601 time it was sent or arrived, missing for items from before times were kept; `from?`, `body?` and `spoken?`: who sent it when it wasn't the user, see [Who a message is from](#who-a-message-is-from); `previews?{id, titles[]}`: an assistant reply with things to look at, see [Session replies on the phone](#session-replies-on-the-phone)), `count`, `denials[]` (what Claude was refused in its last turn, such as `Bash(npm run build)`; empty unless `session.state` is `blocked`), `fileGuess?` (an `ask` session: where it most likely belongs if kept, see `session.file`) |
| `session.cancelMessage` | `id` | `taken` (false when nothing could be taken back), `text`, `attachments` (how many went with it): takes back the user's last message while it waits for the turn to end or Claude hasn't started on it (the session's `canTakeBack: true`); if Claude had started, it stops. Put `text` back in the message box. Desktop: Esc does this, as Cancel and Edit. Only on Macs with the `cancelMessage` feature |
| `session.archiveAnswer` | `id`, `archive` (true: archive it; false: keep it open) | `answered` (false when it didn't ask), `archived`: the user's answer to a session with `asksArchive: true`. A session never archives itself on its own word: when it tries without the user saying so, it gets `asksArchive: true` and `state` `waiting`; show "Archive this session?" with Archive and Keep It Open. Only on Macs with the `archiveAsk` feature |
| `session.dismissQuestion` | `id` | `dismissed` (false when nothing waited): the user dismisses what the session asks, stuck or no longer worth an answer. It stops waiting (`questionLeftBehind` turns true, or `asks` goes and the overview session drops its copy); a later question waits again. Only on Macs with the `dismissQuestion` feature |
| `session.send` | `id`, `text`, `spoken?` (true: said out loud and the reply will be read aloud), `display?` (what the conversation shows instead of `text`, such as "📋 Pasted text · 42 lines" for a long paste; Mac 2026-12-11 and later, older Macs show `text`) | `sent`. While the session has `asks` (a question it put to the overview session, which the overview may also answer), the text answers that question: the session and the overview are both told, and `asks` goes away (Mac 2026-12-08 and later; show `asks.question` with its `options` as buttons above the box, the session's `state` is `waiting`). While a usage limit is reached it fails with `limited`, whose `message` says until when: keep the text in the box and let the user send it later |
| `usage.get` | | How much of the plan's usage limits is used, as Claude Code reported it with its last turn: `brain`, `limited` (a limit is reached: nothing can be sent until it resets), `limit?{title, text, resetsAt?, resumeAt, since}` (`text` is a sentence to show as is; sessions it stopped carry on at `resumeAt`, Unix seconds), `checked?` (when it was reported), `windows[]{id (five_hour/seven_day/…), title (5-hour, Weekly…), percent?, resetsAt?, status (allowed/allowed_warning/rejected)}`. Show `limit.text` across every screen while `limited`, and lock every message box |
| `session.new` | `space`, `title?`, `scope?`, `message?`, `spoken?` (as for `session.send`), `assistant?` (Plan only: an assistant session, as `assistant.open` makes), `ask?` (started from Ask Mindmill: listed under Questions, apart from the work sessions), `incognito?` (nothing of it is kept; see [Asking and incognito](#asking-and-incognito)), `factory?` (a factory id: a Build session about that factory, told what it is doing, in its scope unless `scope` is given; listed with `aboutFactory`. Mac 2026-12-08 and later) | `id` |
| `session.keeping` | `id`, `keeping` (`saved`/`incognito`) | `keeping`. Sessions are saved by their first message (Mac 2026-12-08 and later): show no Save or Abandon. `keeping: undecided` only means nothing is written in it yet; the Mac drops such a session when the user leaves it. Offer an Incognito switch when starting a session, before anything is written (`session.new` `incognito`), and show a quiet line on an incognito session. An incognito session is never written to disk, the AI is told to keep nothing from it, `session.get` gives it no `suggestions`, archiving it deletes it, and it is gone (its transcript too) when Mindmill closes. Sessions without `keeping` are saved |
| `session.capture` | `id`, `url`, `text`, `title?`, `browser?` (where it was opened, as Claude is told: "the Mindmill app's browser" from Windows; default "the Mindmill app on my phone") | `shared`, `words`. A page the user opened on the phone, where they are signed in, for a reply's `capture` block: the Mac saves its text and tells the session where it is, and the conversation shows "🌐 Shared “title” (N words)" (Mac 2026-12-11 and later). A reply ending with a fenced `capture` block (one URL per line) asks for this: show a button per URL that opens it in the app's own browser with a Share with Mindmill button, which sends the page's visible text here. On an older Mac (`unknown method`) say it can't take pages yet |
| `session.backgroundAnswer` | `id`, `option` | `answered`. Picks a choice in what a background session waits for (`background.prompt`, see [Background sessions](#background-sessions)); `gone` when it no longer waits for it (Mac 2026-12-11 and later) |
| `session.trust` | `id`, `trust` (bool) | `trusted`. Answers a session's `trustAsk {folders[], why}` (in `session.get`'s `session`): it asked to have folders trusted in Claude Code, which `claude --bg` needs. Show it as a card with the folders, `why`, and Trust / Not Now buttons; trusting writes Claude Code's own setting on the Mac and the session goes on (Mac 2026-12-11 and later) |
| `session.file` | `id`, `space` (`plan`/`build`) | `space`. Keeps a conversation started from Ask Mindmill (`ask: true`) as work: it leaves Questions and lists with the sessions of `space`, moving there when it was in the other one (Mac 2026-12-11 and later). See [Asking and incognito](#asking-and-incognito) |
| `session.abandon` | `id` | `abandoned`: the session is deleted with what Claude Code kept of it. Kept for older apps |
| `session.restore` | `id` | Brings an archived session back (Mac 2026-12-08 and later; older Macs: `session.archive` `archived: false`). Ask the user first ("Bring it back?"); Cancel does nothing. `{restored: true, session}` (as in `sessions.list`; missing for a linked conversation, which only leaves the archive): open it. When Claude Code no longer has its conversation, the session carries on from the messages the Mac kept. `{gone: true, message}`: nothing of it was left, so the Mac deleted it: drop it from the list and show `message`. The Mac also deletes archived sessions by itself after the days set in its Settings (a month unless changed) |
| `session.stop` | `id` | `stopped`: stops what the session is doing, without asking (Mac 2026-11-24 and later; before that, run the `session.stop` action, which asks first) |
| `session.archive` | `id`, `archived` (false takes it out of the archive) | `archived` |
| `session.prAnswer` | `id`, `answer` (`archive`, `cleanUp` or `keep`) | `answer`, `text` (what the Mac did, in a sentence or two), `archived`; see [Merged and closed pull requests](#merged-and-closed-pull-requests) (Mac 2026-12-04 and later) |
| `app.structure` | `scope?` | `scope`, `modes[]`; see [App structure](#app-structure) |
| `kb.run` | `args[]`, `stdin?` | `output`: runs the `kb` command; reaches whatever has no method yet |

### Plan sessions

The Mac's Plan → Sessions lists every Plan conversation the user can come back to, wherever it was started: in
Sessions, from a research, an idea, a discussion, a follow-up, a meeting, a goal, an entry, or the Ask window. Show
the same list on the phone from `sessions.list`.

Each item has:

- `kind`, `kindTitle` (Plan items, and Build items with `ask`; left out for other Build sessions): the section it goes in. In this order: `assistant`
  (Assistant), `workItems` (Work items: creating PBIs and bugs), `research` (Research), `ideas` (Ideas),
  `discussions` (Discussions), `followups` (Follow-ups), `meetings` (Meetings), `goals` (Goals), `entries` (On
  entries: any other KB entry), `questions` (Questions: everything else). Show a section only when it has items.
- `origin` (optional): what it was started from, an entry id (`acme/research/2026-11-20-auth`), or `goals/<name>` for
  a goal. Open it with `entry.get` (or the phone's own screen for it).
- `archived`: archived by the user. Archived items don't count anywhere and never "need you"; list them last, folded,
  as "Archived · n". A Plan session that gets a new message comes out of the archive by itself.
- `needsYou`: it waits for the user (a question, or a tool it was refused). Always show these, however old.
  `waitsFor` (optional) says why in a line ("Asks: Which database?"); show it under the title.
- `factory` (optional, Build): `{id, name, workItem}` when a software factory started it (or its lead). Say so on
  the row, so the user knows where a session that needs them comes from.
- `link` (optional): `{screen, id}` for a conversation that lives in its own place on the Mac rather than in a
  session: a meeting's chat (`screen: "meeting"`, `id`: the meeting entry), a goal's coach (`screen: "goals"`, `id`:
  the goal id) or one of the Ask window's conversations (`screen: "ask"`, `id`: the conversation; Macs before
  2026-12-03 had one per scope and gave the scope). Its `id` starts with `link:` and its `role` is
  `linked`; `session.get` and `session.send` don't take it. Tapping it opens the matching screen on the phone, or
  the Mac with `app.show` `screen`/`id`. It can be archived like a session.

Without `archived: true`, archived items are left out. With `scope`, the list is what the Mac shows for that scope:
sessions in the scope or in a scope it includes (the split layout's Overview includes every scope), sessions on an
entry the scope shows (an entry tagged with the scope counts, so a research in `acme` tagged `android` shows in
both), and sessions with no scope. Without `scope`, every session.

The Mac groups them like this: items updated in the last 14 days (and any that are running or need the user) go in
their `kind` section, newest first; the rest go in a folded "Older · n" section; archived ones in a folded
"Archived · n" section at the bottom. The Plan badge counts `needsYou` items that aren't archived.

Archive and unarchive with `session.archive` (`id`, `archived`), which also takes `link:` ids. The `session.archive`
action does the same for sessions.

### Background sessions

A project's own skill can start Claude Code background sessions (`claude --bg`) from a Mindmill session, as the twin
contract does for its platform sessions. Mindmill doesn't run them: it finds them in `claude agents` and lists them as
members under the session that started them (Mac 2026-12-11 and later), with their transcript and state; `blocked`
means one waits in Claude Code for a permission or an answer. Such a session carries `background {id, name, attach}`.
Its lead talks to it, so show no message box: say that Claude Code runs it and that it can be answered from the Mac
(`attach` is the command), and offer `session.stop`. `session.send` to it adds a line saying so and sends nothing. While it is `blocked`, `background.prompt {title, detail, options[]}` is
what it waits for in Claude Code (a permission, a new MCP server, a question), read from `claude logs`: show the title,
the detail and a button per option, and answer with `session.backgroundAnswer {id, option}` (the option's index);
the Mac picks it in Claude Code and the state moves on. Without `prompt`, say it waits in Claude Code on the Mac.

### Long pastes

Text pasted into a message box with 8 lines or more, or 800 characters or more, doesn't fill the box: it shows above
it as a chip, "Pasted text · 42 lines" ("1 line" for one), with a button that removes it; tapping the chip shows the
text. On send, `text` is what was typed, a blank line, then each pasted text; `display` is what was typed, then a line
`📋 Pasted text · N lines` per paste. Sending works with only pasted text. KBCore's `PastedText` holds these rules.

### Session replies on the phone

What `session.get` gives is the Mac's transcript as is:

- `tool` items are the steps Claude took, one line each: `<tool>\t<summary>[\t<command>]` (a `Bash` step has Claude's
  description, then the command). The Mac folds consecutive tool items into one collapsed "steps" row; a user or
  assistant message starts a new one.
- An assistant reply that asks the user ends with a fenced ` ```choices ` block (` ```choices multi ` for several
  answers), one option per line, the recommended one first and marked `(Recommended)`; a ` ```strategy ` block lists
  strategy slugs the same way. Show the options of the **last** reply as buttons while the session waits for the user
  (`state: waiting`, not `busy`); a tap sends the option's text, without `(Recommended)`, with `session.send` (several
  picks joined with `, `; a strategy as `Use the “<title>” strategy (<slug>).` or `No strategy.`). Older replies'
  options are plain text.
- An assistant item with `dismissed: true` is a question the user dismissed (`session.dismissQuestion`): show it
  smaller and greyed out with "You dismissed this question", so it doesn't take focus but stays on record.
  `session.dismissQuestion` on a session with `asksArchive` means Keep It Open.
- `session.questionLeftBehind: true`: the session's last reply asks something, but the user has since written in a
  session of the same work (its lead, a member, or the session the overview session asked about), so it doesn't
  wait for an answer: show its choices as history, not as buttons to answer, and don't count it as needing the user.
- A reply that asks the user to choose between things to see has a ` ```previews ` block (`Title | /path` per line)
  before its choices: don't show the block as text. Its item in `session.get` carries `previews{id, titles[]}` (Mac
  2026-12-09 and later): show a "Review options" button that opens `preview.get` with `delivery` = `id` and `path`
  `index.html` in the preview web view, which also fetches the slides (relative paths) through `preview.get`. The
  page is a slideshow: previous/next, swipe, arrow keys, pinch and buttons to zoom.
- `state: blocked` means Claude was refused a tool; `denials[]` says what. The `session.allow` action (`id`) allows it
  for that session and asks Claude to try again.
- `spoken: true` on `session.send` and `session.new` (Mac 2026-11-24 and later; older Macs ignore it) asks Claude for
  a short spoken-style answer. The transcript shows the message as the user said it, with `spoken: true`.
- **Nothing runs in parallel in a session.** A message sent while it works (typed or said) shows in the transcript
  at once but waits; `session.queued` counts those. When the turn ends they go to Claude together, as one turn,
  asking it to answer each and to say which it is answering when there are several. Show "n waiting: it gets to
  them when it's done" above the input while `queued` > 0. (Macs before 2026-12-03 queue each as a turn of its own.)
- `session.changed` comes for every change of the transcript: a message sent or queued, a stop, a note from the
  app, as well as Claude's own output.

#### Who a message is from

Claude reads everything it is sent as a user turn, but not all of it is the user's: another session writes to it,
Mindmill tells it a limit has reset, a software factory gives it its next step, the voice assistant passes on what
the user said. Those items have `from{name, kind}`:

| `kind` | Who | `name`, for example |
|---|---|---|
| `session` | another session (a lead, a member, a reviewer) | Session “Login screen” (lead) |
| `overview` | the overview session | Overview |
| `app` | Mindmill itself: carry on after a limit, a build's result, an offer | Mindmill |
| `factory` | a software factory | The factory |
| `voice` | the voice assistant of live voice: what it handed to the session, and what it said out loud | Voice |
| `cli` | the `kb` command line | The command line |
| `person` | someone the user shares a factory with, answering one of its sessions | Ann |

Draw these on the left, like Claude's replies, never on the right where the user's own messages go, in a look of
their own (another colour, an icon for the kind) with `name` above them. `body` is the message without the sender
line that `text` starts with for older apps (`✉ <name>`); show `body`. An item without `from` is the user's (role
`user`) or Claude's (role `assistant`). `spoken: true` marks what was said out loud: the user's words in live voice,
and the voice assistant's (role `assistant`, `from.kind` `voice`).

#### Asking and incognito

Ask Mindmill (the phone's home card, the Mac's Ask window) starts a conversation that is kept
like any other, but isn't work: `session.new` with `ask: true` (and `assistant: true` in Plan). It lists with
`ask: true`: in Plan under its `kind` (Assistant or Questions); in Build with `kind: "questions"` and `kindTitle:
"Questions"`, in a Questions section after the scopes' sessions, never among them. It counts toward "needs you" as
usual.

When the user leaves such a conversation on the phone, ask whether to keep it, with three buttons: keep it in Plan,
keep it in Build (`session.file`), or don't keep it (`session.abandon`). Preselect the space in `session.get`'s
`fileGuess` (`plan`/`build`, given while the session is `ask`: Build when it was about code); dismissing the question
stays in the session. Incognito ones aren't asked about. A Mac without `fileGuess` can't file them: don't ask.

`incognito: true` on `session.new` (or `voice.start`'s `newSession`) starts it incognito, as `session.keeping`
`incognito` makes an open one: the Mac never writes it to disk, Claude keeps no transcript of it, and it isn't added
to prompt history. It lists with `keeping: "incognito"` while it exists; archiving it deletes it, and it is gone when
Mindmill quits. Offer it as a switch where a question is started, and mark incognito sessions with an icon in lists
and in the chat.

### Merged and closed pull requests

The Mac follows each Build session's pull request by itself (whether or not a window shows it). When it merges or
closes, the session's transcript gets a `status` item saying so ("Pull request #12 was merged into main."), once per
pull request, and the session's `sessions.list`/`session.get` item gets `prOutcome`:
`{number, url?, state (merged/closed), base, main, inMain, mine (the user's own pull request), text (the transcript's
line), at (Unix seconds), asks, cleanUp, question?, detail?, answer? (archive/cleanUp/keep)}`.

While `asks` is true, show an offer on the session screen, in the layout: `text`, then `question` and `detail`, and
the buttons Keep, Archive and, when `cleanUp` is true (the user's own pull request merged into main), Archive and
Clean Up. Send the choice with `session.prAnswer`; show its `text`. Keep leaves the session in the list and it
doesn't ask again; Clean Up archives it and removes its worktree and branches where nothing would be lost (what
would lose something stays, and `text` says what). Older Macs have no `prOutcome`.

### App structure

`app.structure` (`scope?`, the current scope when left out) gives the Mac's sidebar for each mode, in the user's
order, so the phone can show the same structure:

```json
{"scope": "acme", "modes": [
  {"id": "plan", "title": "Plan", "sections": [
    {"id": "today", "title": "Today", "icon": "sun.max", "count": 3},
    {"id": "sessions", "title": "Sessions", "icon": "bubble.left.and.text.bubble.right", "count": 2, "needsYou": 1},
    {"id": "research", "title": "Research", "icon": "binoculars", "group": "Planning", "count": 1}
  ]},
  {"id": "build", "title": "Build", "sections": [
    {"id": "overview", "title": "Overview", "icon": "binoculars.fill"},
    {"id": "scope:android", "title": "Android", "icon": "folder", "group": "Sessions", "count": 4, "needsYou": 1}
  ]}
]}
```

Each section: `id`, `title`, `icon` (an SF Symbol name; map it to the phone's own icons), `group?` (the sidebar
heading it sits under: `Planning`, `Work`, `Sessions`; none for the rows at the top), `count?` (what the Mac shows
as the row's badge: open items, or sessions), `needsYou?` (how many wait for the user; show it prominently).

Plan's sections, in order: `today`, `reminders`, `goals` (across scopes), then for the scope `project`, `sessions`,
`overview` (only when the scope has one), the Planning rows in the user's order (`notes`, `inbox`, `decisions`,
`meetings`, `discussions`, `ideas`, `research`, `facts`, `followups`, `references` by default), then the Work rows in the user's
order (`backlog`, `pullRequests`, `architecture` by default). A section id that is a KB section (`research`,
`followups`…) lists with `entries.list` `section`; `sessions` with `sessions.list` `scope`; `pullRequests` with the
`prs.list` action; `today`, `reminders`, `goals` with the `today.plan`, `reminders.list`, `goals.list` actions;
`project` with `projects.list`.

Build's sections: `overview` (the overview session), `factories` (the software factories), `testing`, then one
`scope:<id>` per scope with recent Build sessions (grouped under `Sessions`; its sessions are the `sessions.list`
items with `space: "build"` and exactly that `scope`; `scope:` alone is the sessions with no scope), and `archived`
when some are archived.

The order changes when the user drags rows on the Mac; fetch it again on `index.changed` and when the app comes to
the front.

### Projects and scopes

A project (such as Acme Go) has **locations**, the folders on the Mac its code lives in, each with a name, and
**scopes**: one project-wide scope that shows everything in the project, and one per app or part (Android, iOS…).
A scope works on some of the project's locations (`paths`), can also show other scopes of the project (`includes`),
and can read other scopes' knowledge without changing their code (`related`). The phone keeps its own current
scope per Mac; `project.select` (an action) also makes it the Mac's current one.

| Method | Params | Result |
|---|---|---|
| `projects.config.get` | | `current` (the Mac's current scope id, or null), `home` (the Mac's home folder), `projects[]`: `{id, title, locations[]{name, path, exists, repository}, scopes[]{id, title, wide, paths[], remotes[], includes[], related[], entries}}`. Paths start with `~` for the home folder |
| `projects.config.save` | `id?` (none or `""`: a new project), `project{title, newId?, locations[]{name, path}, scopes[]{id?, title, wide?, paths[], remotes?[], includes?[], related?[]}}`, `instance?` (a new project only: the id of the [instance](#instances) to add it to; left out, the open one) | `id` (the project's), `scopes[]` (its scope ids, in order), `instance` (the instance's id). Fails with `bad_params` and a message to show as is |
| `folders.list` | `path?` (default `~`) | `path`, `parent` (null at the home folder), `folders[]{name, path, repository}`: the folders in it, hidden ones left out. Only folders under the Mac user's home folder |
| `folders.clone` | `url` (a git URL), `parent` (a folder as `folders.list` gives it), `name?` (default: as git names it from the URL), `username?`, `token?` (an access token or password, when the server wants a sign-in) | `folder{name, path, repository}`: the repository, cloned into a new folder in `parent`, to add as a location. Takes as long as the clone: wait up to 15 minutes. Git never asks for a password: the Mac tries the user's git credentials, then the GitHub CLI's or Azure CLI's sign-in for those servers; with `token` it clones with it and git keeps it for later pulls. Fails with `sign_in` (a message to show as is) when the server still wants a sign-in: offer user name and token fields, and a link to make a token on the server; with `bad_params` and a message to show as is when the URL isn't a git URL, the folder exists, or git couldn't clone it |
| `folders.create` | `parent` (a folder as `folders.list` gives it), `name` | `folder{name, path, repository}`: the new, empty folder, to pick as a location or an instance's folder. Fails with `bad_params` and a message to show as is when the name is empty, has a `/`, starts with `.`, or the folder exists |

Saving:
- A new project needs a `title` and at least one location. `newId` (a new project only) is its folder id: lowercase
  letters, digits and dashes, not taken by another project or scope; left out, it comes from the title. A project's
  id can't change once made. Projects can't be deleted from the phone.
- A scope without `id` is new; its id comes from its title (or the `id` given, as for `newId`). `paths` must be
  locations of the project. `includes` names scopes of the same project by id, or a new scope in the same save by
  its title; `related` names scopes of other projects by id. Keys left out keep their value (a new scope: empty).
- The project-wide scope covers everything in the project, so leave its `paths` empty; a path another scope works
  in is dropped from it.
- Exactly one scope is `wide`; with none, a project-wide scope called Overview is added. Leaving out the old
  project-wide scope while another is `wide` deletes it, its entries moving to the new one.
- A scope of an existing project that is left out of `scopes` is **deleted**, and its entries move to the
  project-wide scope. Ask the user first.
- The Mac answers with `projects.changed` (and `index.changed`) to every phone, as it does after `project.select`
  and after any change to projects on the Mac.
- A project's folder can be a new one: make it with `folders.create`, then add it as a location.
- With `instance` set to another instance than the open one, the project goes into that instance's knowledge base;
  the open instance's projects don't change, and the Mac sends no `projects.changed`.

### Instances

A Mindmill **instance** is a knowledge base of its own: a folder on the Mac with its own projects and scopes, and
its own sessions, factories and tests on the Mac. The user keeps as many as they like (work and private, one per
client…). One is open at a time; `hello` names it.

| Method | Params | Result |
|---|---|---|
| `instances.list` | | `current` (the open instance's id), `instances[]{id, name, path, exists, projects}`: `path` starts with `~` for the home folder, `exists` is false when its folder is gone, `projects` is how many projects it has |
| `instance.create` | `name`, `path` (a folder under the home folder: new, empty, or a knowledge base already), `open?` (true: switch to it as `instance.switch` does) | `id`, `switching` (true when it opens it). Fails with `bad_params` and a message to show as is (the name is taken, the folder holds other files…) |
| `instance.switch` | `id` | `switching`: true when the Mac now restarts Mindmill on that instance, false when it was open already. Fails with `unavailable` where the computer can't switch from the phone |

After `switching: true` the connection closes while Mindmill restarts on the Mac (a few seconds). Reconnect with the
backoff above; the new `hello` names the instance and its `scopes[]`. Forget the current scope when it isn't among
them, and refresh what is on screen. Renaming and removing instances is done on the Mac.

### Actions

Everything in Mindmill on the Mac can be done through the same action layer the Mac's buttons, voice and Claude
sessions use, so a change made from the phone shows on the Mac at once.

| Method | Params | Result |
|---|---|---|
| `actions.list` | | `areas[]` (area titles in display order), `actions[]`: `name, area, about, risk (read/write/destructive/external), input` (JSON schema), and `confirmsRisky` |
| `action.run` | `name`, `params{}`, `voice?` (true when said out loud) | `status` (`done`/`needs_confirmation`/`failed`), `speech` (one or two sentences to show or speak), `data?`, `token?` |
| `action.confirm` | `token` | as `action.run` |
| `action.cancel` | `token` | `status: cancelled` |

`needs_confirmation` comes for destructive actions (deleting, stopping) and writes to an outside tool (Azure DevOps,
Jira, GitHub, sending messages): ask `speech` (by voice when talking), then `action.confirm` on yes or
`action.cancel` on no. Tokens expire after two minutes.

Action names are grouped by a dot prefix (`factory.*`, `meeting.*`, `pr.*`…), and each has an `area`: a short group
title such as `Factories` for a generic action browser on the phone. Build that browser from `actions.list`: group by
`area` in the order of `areas[]`, show `about`, and build a form from `input` (types `string`, `integer`, `number`,
`boolean`, `array` of strings; `enum` gives the choices; `required` lists the required ones). Never hard-code the
list; the Mac adds actions over time. The areas and what they hold are in [Action areas](#action-areas).

### Assistant

A general Claude session that can do anything Mindmill can, through the same actions as below (it asks before risky
ones), and uses `kb` for the rest. Use it when the user doesn't know where something is: "start a meeting and
transcribe it", "make a factory for the bugs in Billing", "what did we decide about login?". It is an ordinary Plan
session: it shows in the Mac's session list (Plan → Sessions, under Assistant), in `sessions.list` with
`role: "assistant"`, and can be continued from either side. On the Mac: File → New Assistant Session (⌥⌘A).

| Method | Params | Result |
|---|---|---|
| `assistant.open` | `scope?`, `new?` (true starts a fresh one) | `session` (as in `sessions.list`), `created` (true when it was just made) |

Without `new` it returns the most recent assistant session that isn't archived (in `scope` when given), and makes one
when there is none. Then:

1. `session.get` with `id` (and `since` = items already shown) for the conversation.
2. `session.send` with `id` and `text` for each message the user types or says.
3. On `session.changed` for that id, `session.get` with `since` again. `busy: true` means it is still answering.

When the assistant needs a yes (deleting, stopping, writing to the tracker or GitHub), it asks in its reply; the user
answers in the chat ("yes"). There is no token on the phone's side here. A "New conversation" button calls
`assistant.open` with `new: true`. To start a fresh assistant session only once the user has said something, call
`session.new` with `space: "plan"`, `assistant: true` and the first `message` instead (Mac 2026-11-24 and later; an
older Mac makes an ordinary Plan session).

### Factory editor

A factory's whole configuration, for a full editor on the phone. `rules` uses the same keys the Mac stores:

| Key | Type | Meaning |
|---|---|---|
| `scopes` | string[] | Scope ids it takes work from (at least one; from `options.scopes`) |
| `assignedToMe` | bool | Items assigned to the user |
| `unassigned` | bool | Unassigned items too (assigned to the user first) |
| `pbis`, `bugs` | bool | Which kinds (at least one) |
| `sprint` | string | `current`, `currentAndNext`, `any` (`options.sprint`) |
| `resumeStarted` | bool | Also the user's items already in progress that no session works on |
| `newWorkItems` | string | `never`, `propose`, `create` (`options.newWorkItems`) |
| `questions` | string | `whenUnsure`, `checkpointsOnly`, `never` (`options.questions`) |
| `defaultStrategy` | string | A strategy slug; `""` = one session without a strategy (`options.strategies`) |
| `strategyRules` | object[] | Exceptions, first match wins: `{id?, match, value, strategy}`; `match` from `options.strategyMatch`; `value` (a tag or words) is needed when that choice has `needsValue` |
| `checkpoints` | string[] | Checkpoint ids where it stops to ask (`options.checkpoints`) |
| `customCheckpoints` | object[] | The user's own moments to ask: `{id?, title, instruction, on}` |
| `askTexts` | {string: string} | Changed wording per ask point: `unsure`, a checkpoint id, or `custom:<id>`; leave a key out for the default text |
| `openPRs`, `completePRs` | bool | Open pull requests; also complete (merge) them |
| `mergeToMain` | bool | Without pull requests (`openPRs` false): merge each finished item into the default branch and push it. Offer the four ways as one choice, from `options.delivery[]{id, title, summary, openPRs, completePRs, mergeToMain}`: picking one sets the three keys as it has them |
| `maxParallel` | int | Work items at once (`options.maxParallel`) |
| `duration` | string | `untilStopped`, `hours`, `until` (`options.duration`) |
| `hours` | number | For `duration: hours` |
| `until` | string | ISO 8601 date-time with zone, for `duration: until`, e.g. `2026-11-23T18:00:00Z` |

`questions: never` turns asking off; `whenUnsure` also asks when unsure (the `unsure` ask point); `checkpointsOnly`
asks only at the ticked checkpoints and custom ones.

Saving: unknown keys and `null` values are ignored, keys left out keep the factory's current value (a new factory:
the default from `factory.config.get`), and `strategyRules`/`customCheckpoints` items without a valid `id` get one.
A value of the wrong type fails with `bad_params` and a message naming the key (`rules.maxParallel isn't valid.`).

| Method | Params | Result |
|---|---|---|
| `factory.config.get` | `id?` (none: the defaults for a new factory) | `factory` (`{id, name, status (never/running/paused/windingDown/stopped), running}`, or `null` for a new one), `name` (its name, or a suggested one for a new factory), `rules{}`, `problems[]` (what stops it from starting; empty when it can), `options{}` |
| `factory.config.save` | `id?` (none or `""`: create), `name`, `rules{}` | `id`. Fails with `bad_params` whose `message` is the problems joined by spaces (no scope, nothing to ask at, an exception without a value, an end time that has passed), to show as is. Changing a running factory tells its sessions at work |
| `factory.config.delete` | `id` | `deleted`. Stops it first when it runs. Ask the user before calling |

`options`:

```json
{
  "scopes": [{"id": "billing", "title": "Billing"}],
  "strategies": [{"slug": "", "title": "No strategy (one session)"}, {"slug": "tdd", "title": "Test first"}],
  "checkpoints": [
    {"id": "planReady", "title": "When the plan is ready, before writing code", "detail": "…", "requires": []},
    {"id": "beforePR", "title": "Before opening a pull request", "detail": "…", "requires": ["openPRs"]},
    {"id": "beforeComplete", "title": "Before completing (merging) a pull request", "detail": "…", "requires": ["openPRs", "completePRs"]},
    {"id": "beforeMerge", "title": "Before merging into the default branch", "detail": "…", "requires": ["mergeToMain"], "unless": ["openPRs"]}
  ],
  "unsureAsk": {"id": "unsure", "title": "When it's unsure about something that matters", "instruction": "…"},
  "sprint": [{"id": "current", "title": "Current sprint"}],
  "questions": [{"id": "whenUnsure", "title": "Ask when unsure, and at the checkpoints"}],
  "newWorkItems": [{"id": "propose", "title": "Propose them for my approval"}],
  "duration": [{"id": "untilStopped", "title": "Until I stop it"}],
  "strategyMatch": [{"id": "tag", "title": "Tagged", "needsValue": true}],
  "maxParallel": [1, 2, 3, 4, 5, 6, 8, 10],
  "delivery": [{"id": "mergeToMain", "title": "Merge into main when done; no pull request", "summary": "…",
                "openPRs": false, "completePRs": false, "mergeToMain": true}]
}
```

`scopes` lists only scopes with a tracker. A checkpoint whose `requires` keys aren't all true in `rules`, or one of
whose `unless` keys is true, doesn't apply: grey it out. Start, pause, resume and stop with the `factory.*` actions; `factories.status` lists them, and
`factory.changed` tells when one changed.

### Factory board

`factory.board` (`factory`, `refresh?`) is the board the Mac shows for one factory, for a phone to show the same:
five lanes, Up next, Working, Needs you, In review, Done, in that order, each with its cards. It takes a few seconds
the first time, because it asks git and the pull requests (GitHub with `gh`, Azure DevOps with `kb pr list`) where each item's
code is. Later calls reuse that for a minute; `refresh: true` asks again now and fetches from the remote. Its
`data`:

- `factory`: as in `factories.status`. `summary`: what it does now, in a sentence ("Running: 2 of 3 places in use, 1
  waits for you, 13 in review."). `rules{openPRs, completePRs, mergeToMain, maxParallel, delivers}` (`delivers`: what happens to the
  code, in a sentence). `checked?`: when git was last asked (seconds since 1970).
- `main{branch, inMain[], waiting[], branchOnly[], text}`: the factory's work against the default branch, by work
  item number, and `text`, a few sentences on what testing the default branch gives. Show it above the board:
  it answers "what's in main?".
- `lanes[]`: `id (upNext/working/needsYou/review/done), title, caption, count, cards[], empty, more?` (`empty`: what
  to say when it has no cards; `more`: Up next has that many more than it lists).
- A card: `workItem, title, scope, kind (task: the factory works or worked on it; next: it would take it), lane, bug,
  url?` (the work item in the tracker), `strategy?`. A `next` card adds `unassigned, continues` (it is already in
  progress). A `task` card adds `started, finished?, outcome?, active, busy, now?` (what it does now, or how it
  ended, in a line), `session?, sessionTitle?, helpers?` (how many more sessions work with it), `questions,
  answeredForYou`, and:
  - `waits?`: why it is in Needs you. `kind` is `question` (the factory asks: answer with `factory.answer`
    `question`), `session` (its session ended with a question: send the answer with `session.send`) or `blocked`
    (it was refused something it needs: open the session). With `text` and `options[]`.
  - `landing?`: where its code is. `state` is one of `main` (merged into the default branch), `mergedElsewhere`,
    `pullRequest`, `closed` (closed without merging), `pushed` (a branch, no pull request), `local` (not pushed),
    `nothing` or `unknown` (no copy of the repository on the computer). With `title` (a few words for a chip),
    `detail` (a sentence: where it is and what testing the default branch gives), `main`, `inMain`, `branch?`,
    `pr?{number, url, state (open/draft/merged/closed), base}`, `after?{number, branch}` (its pull request
    targets that one's branch, so it reaches main after that one), `unpushed?`, `uncommitted?`.

A finished item whose pull request is still open is in In review, not Done; Done is what is merged or closed.
Put an item back with `factory.item.requeue`, and skip one in Up next with `factory.item.skip`.

### Notes, suggestions and sharing

Plan has a **Notes** section (`notes`, a KB section like the others: `entries.list`, `entry.get`, `entry.new`): the
user's notes that don't fit anywhere else yet. Notes are private by default. `fields.status` is `open` or `filed`
(everything in it has gone where it belongs).

Sessions, notes and reviews **suggest** what should go into the knowledge base (a fact, a decision, an idea, a
follow-up, a reference, an architecture note, a backlog item, a note): each suggestion is an inbox entry waiting for
the user. Show them where they came from, each with **Add** (`inbox.approve`) and **Dismiss** (`inbox.reject`):

- `session.get` has `suggestions[]` for the session: `{id, section, title, summary, reason}` (`section` is where it
  goes when added).
- `entry.get` has `suggestions[]` in the same shape for a note (and an idea or research), proposed from it.

Every entry can be **private** (only in the knowledge base on the Mac) or **shared** (a copy in the project's
repository, part of its next commit and pull request). Making a shared entry private removes the repository's copy.

| Method | Params | Result |
|---|---|---|
| `entry.get` | `id` | as above, plus `sharing{state, title, shared, canChange, repo?}` (`state`: private/noRepository/uncommitted/unpushed/pushed/local/missing; `title` says it in words; `canChange` is false for inbox entries and in scopes without a repository) and `suggestions[]` |
| `entry.share` | `id`, `shared` (boolean) | `sharing` (as in `entry.get`) |
| `sharing.defaults` | `scope?` | `scope`, `repo?` (none: everything stays private), `defaults[]`: `{section, title, visibility}` (`visibility`: private/shared), for each kind of entry |
| `sharing.setDefault` | `scope?`, `section`, `visibility` (private/shared), `applyExisting?` (true also changes the entries already there) | `changed` (how many existing entries changed) |

### Skills, plugins and tools

What the session's AI (`hello.brain`) can use, managed from the phone as on the Mac. With a brain that has no
plugins (Codex), the plugin methods fail with `unavailable`.

| Method | Params | Result |
|---|---|---|
| `skills.list` | `session?`, `scope?` | `skills[]`: `{name, command, description, source, plugin?, location?, scope?, editable}`. `command` is what to type (`/mindmill:idea`), `source` is plugin/user/project/command; `location` (user: for every project, project: only in the scope's repository) and `scope` are set for the user's own skills, which are `editable`. Typing `/` in a session's composer lists these, filtered by what follows the slash, in a scrollable list over the keyboard; picking one puts `command` and a space in the composer |
| `skill.get` | `name`, `location`, `scope?` | `name`, `description`, `content` (the whole SKILL.md) |
| `skill.save` | `name`, `location`, `scope?` (for project), `content` | `saved`; a new name creates the skill |
| `skill.draft` | `description` (what it should do, in the user's words), `name?`, `location`, `scope?`, `content?` (the current text, when changing one) | `name`, `content`: the AI writes the SKILL.md (or changes `content` as described); not saved until `skill.save` |
| `skill.delete` | `name`, `location`, `scope?` | `deleted` |
| `plugins.list` | `available?` (true adds what the marketplaces offer), `query?` (filters those by name and description) | `plugins[]`: `{id, name, marketplace, version, scope, enabled, description?}`, `available[]`: `{id, name, marketplace, description?, installs?}`, at most 50, the most installed first (marketplaces offer thousands: let the user search) |
| `plugin.set` | `id`, `enabled` | `done` |
| `plugin.install` / `plugin.uninstall` | `id` | `done` (new plugins work in sessions started after it) |
| `mcp.list` | | `servers[]`: `{name, target, status (connected/needsAuth/failed/unknown), origin (user/claude.ai/plugin), removable}`, `connectorsURL?` (where the AI's account manages connectors; open it in the browser) |
| `mcp.add` | `name`, `url`, `transport?` (http/sse) | `done` |
| `mcp.remove` | `name` | `done` |

### Voice

The phone never stores an API key and never gets one back: it can send one the user types for the Mac to keep
(`voice.key.set`), and only learns whether the Mac holds one. It asks the Mac which engine to use:

- **keyless** (default): the phone recognises speech on the device, sends the text with `voice.say`, and speaks the
  `voice.sentence` events with its own text-to-speech as they arrive.
- **api**: the phone streams microphone audio to the Mac in `voice` binary frames and plays the `pcm24k` frames
  that come back. The Mac holds the real-time API connection and the key. When it fails (bad key, quota, network),
  the Mac sends `voice.fallback` and the conversation carries on keyless.

| Method | Params | Result |
|---|---|---|
| `voice.config` | | `engine` (`keyless`/`api`), `provider?`, `providerName?`, `model?`, `rate` (speech speed, 0.5–2), `voice?` (a voice name hint), `confirmsRisky`, `language` (`auto`/`da-DK`/`en-US`) |
| `voice.start` | `scope?`, `engine?` (`keyless` forces keyless), `session?`, `newSession?` (`{space: plan/build, assistant?, ask?, incognito?, factory?}`, the last three as for `session.new`) | `conversation`, `engine`, `session?`, `newSession?`. With `newSession` (and no `session`): live voice for a new session, as with `session` except that it has none yet; the first thing the user asks starts it (in `scope`), and the `voice.session` event names it. The result has `newSession: true` (an older Mac leaves it out and starts an ordinary conversation: end it and use on-phone live chat). With `session`: live voice in that work session through the voice API (only when `voice.config` says `api`; otherwise it fails with `unavailable` and the phone talks live on its own). The voice model hands what the user says to the session and says its progress and answer as they come; the session's messages arrive as usual with `session.changed`. The session's transcript gets the whole conversation: what the user said (`role: user`, `spoken: true`), what the voice model handed over (`from.kind: voice`) and what it said out loud (`role: assistant`, `spoken: true`, `from.kind: voice`), so the chat shows it all and the `voice.transcript` events are only for what is being said right now. Requests made while the session works wait and go together (as for `session.send`); the voice model says when one waits, and when several are open it says which one an answer is for. Its progress and answers wait until it has finished a sentence, so it never cuts itself off. Stream audio and play it as for the API engine; on `voice.fallback`, end it and carry on with on-phone live chat |
| `voice.say` | `conversation`, `text` | `turn`, `queued` (true: the brain is still answering; this waits and goes after it, together with anything else said meanwhile, and its sentences come under this `turn` then). Macs before 2026-12-03 stopped the answer under way instead |
| `voice.interrupt` | `conversation` | `stopped`: the user talked over the answer; the Mac stops the turn and the phone stops speaking. Send it only once the recogniser heard words, not on sound alone: the phone's own speech coming back through the microphone must not stop it |
| `voice.end` | `conversation` | `ended` |
| `voice.test` | `provider?` (default: the one in use) | `ok` (boolean), `message` (for the user), `providerName?`: checks the voice API key the Mac holds |
| `voice.providers` | | `providers[]{id, name, available (works end to end; the others are listed for later), hasKey, keyPage (where to get a key), models[], model, voices[], voice}`, `active?` (the provider in use), `engine` (`keyless`/`api`, as `voice.config`) |
| `voice.key.set` | `provider`, `key`, `use?` (default true) | `saved`, `ok`, `message` (the key checked as `voice.test` does). The Mac keeps it on the Mac only; the phone forgets it once sent. With `use` (and an `available` provider), voice goes through that provider from now on |
| `voice.key.remove` | `provider` | `removed`; when it was in use, voice goes back to keyless |
| `voice.use` | `provider?` (absent or empty: keyless), `model?`, `voice?` | as `voice.config`. A provider the Mac holds no key for, or one not `available`, fails with `bad_params` |

| Event | Data | What to do |
|---|---|---|
| `voice.sentence` | `conversation, turn, index, text` (`index` starts at 0 in each turn) | Speak it (queue after the previous one) |
| `voice.done` | `conversation, turn, text` | The whole reply; listen again once speaking ends |
| `voice.action` | `conversation, name, status, speech, data?` | Show a card for what was done |
| `voice.error` | `conversation, message` | Say it briefly and listen again |
| `voice.transcript` | `conversation, role (user/assistant), text, final` | API engine: show the text. `text` is everything so far in that turn (a non-final one replaces the last), and the user's turn ends with a final one |
| `voice.state` | `conversation, state (listening/thinking/speaking)` | API engine: show the state |
| `voice.clear` | `conversation` | API engine: the user barged in; drop queued audio now |
| `voice.session` | `conversation, session` | Live voice for a new session started it with the user's first request: show that session, with this conversation going on in it |
| `voice.fallback` | `conversation, reason (badKey/quota/network/keyLocked/other), speech, message?` | Speak `speech`, then carry on keyless in the same conversation; show `message` (why, and what to do). `keyLocked`: the Mac is waiting for its user to allow reading the key (macOS asks for the login password once, when Mindmill moves a key it kept in the Keychain); sending the key again with `voice.key.set` also fixes it. `message` quotes the provider's own words when it gave any |

### Testing and deliveries

The Mac builds and tests what sessions and factories make, and delivers builds and previews to the phone.

| Method | Params | Result |
|---|---|---|
| `test.status` | `scope?` | `targets[]`: `id, type, title, method, methodTitle, ready, unavailable?` (why this computer can't deliver it, e.g. an iPhone build on Windows), `checklist[]{id, title, status (ok/missing/unknown), required, help}` (`ready` is true when every `required` item is ok; the others, like Tailscale for away from home, don't block); `compatibility{checked, good, findings[]{title, detail, canStill, cannot}}`; `checking` (true while the computer's tools are still being looked at, right after it starts: what depends on them is `unknown`, not `missing`, nothing is `ready` yet; ask again in a few seconds); a phone gets only the targets it can try itself (Android: Android apps and websites; iPhone: iOS apps and websites), each with `kind` (apk/url/preview…: how it reaches the phone); `deliveries[]` (`id, scope, target, kind, title, state (building/ready/sent/installed/failed), created, number?, platform?, url?, size?, message?, session?, hasLog`: `number` counts a target's builds 1, 2, 3…; show it with `created` ("Build 12 · today 14:32") so builds can be told apart: a `building` one has nothing to install yet, a `failed` one says why in `message`; `session` is the session whose version was built; `hasLog`: `test.log` has its output, also while it builds; `diagnosis?`: for a `failed` one, see below; `step?`: while `building`, what the Mac is doing now ("Building the APK…"); `fixes?`: the build this one is the fixed version of; `versionName?`, `versionCode?`: the app's version as its build says (Android versionName/versionCode, iOS CFBundleShortVersionString/CFBundleVersion), only on app builds (`apk` and iPhone builds, never a website or preview); a new build of a target takes the place of the earlier one from the same copy of the code when that one failed, is the same version, or (`url`) points at the same dev server, and `test.removed` says so; `fix?{session, title?, state, next?, asked}`: a session was asked to fix this build with `test.fix`, `state` being `working`, `needsYou` (it asks the user something first: open the session), `stopped` (it stopped before it finished; telling it to go on brings the build), `building` (the fixed version, `next`, is building), `fixed` or `failed` (how `next` went)); `note?` (none of the scope's repositories is on this computer); per target `working?{step, since}` while a build of it runs (`since`: Unix seconds). A project-wide scope covers its scopes' repositories; the first status of a scope detects its targets |
| `test.download` | `delivery` | `name, size, sha256, chunks`; then the file arrives as `file` binary frames |
| `test.log` | `delivery` | `log` (what the build and tests printed, the last 60,000 characters), `firstError?` (the first error line in it), `live` (true while it still builds: ask again every few seconds to follow it). `not_found` when the delivery has no log yet |
| `test.fix` | `delivery`, `text?` (what's wrong, in the user's words), `new?` (true: a new session even when the build's own could go on) | `session`, `title`, `continued` (true: the build's own session was asked), `speech`. Asks a Build session to fix a build that failed or that the phone couldn't install, with its log: the session whose version it was goes on, else a new one starts in the copy of the code it was built from. When that session finishes without a question for the user, the Mac builds the same target from it again and delivers it as usual, with `fixes` naming the broken build; meanwhile `test.status` shows the broken build's `fix`. A build that worked needs `text`. `failed` with a `message` when it can't (still building, no Claude on the Mac) |
| `test.sources` | `scope?` | `local{branch?, latest, title}` (what a build without a session builds: with `latest` (Mac 2026-12-09 and later, the default) the Mac fetches and builds the newest commit of the repository's main branch, named in `branch`, in a copy of its own, leaving the project's folder alone; otherwise the folder as it is, on `branch`; `title` says which, e.g. "The latest main"), `sessions[]{id, title, branch?}` (Build sessions working in their own copy of one of the scope's repositories). Takes a few seconds: it asks git. Pass a session's `id` as `session` to `test.deliver` to build its version; leave `session` out for the Mac's own |
| `test.installed` | `delivery`, `ok`, `message?` (what the package installer said) | `noted`. A failed install leaves the build `sent`, so it can be installed again, with `message` saying why in plain words (another app signed with a different key, a newer version on the phone) |
| `test.remove` | `delivery` | `removed`: the build and its files are gone from the list (`failed` while it is still building); every client gets `test.removed` |
| `test.send` | `delivery` | `sent`, `platform?`: the delivery goes again, as the `test.delivery` event, to the phones of its platform (all phones when it has none), with a push to those not connected. For a desktop client, which shows `apk` and `testflight` deliveries but never installs them: its "Send to phone". |
| `preview.get` | `delivery`, `path` | `mime`, `base64`: one file of a preview page; load previews in a web view that fetches every request this way. A backend preview's "try a call" panel asks for `try?method=GET&path=/x&body=…`, which the Mac makes against the local service and answers as text |
| `review.list` | `scope?` | `cards: []`: review cards are gone (Mac 2026-12-09); kept so older apps get none |
| `review.respond` | | `speech`: says builds aren't approved any more |

When a build fails, `diagnosis{title, detail, fixes[]}` says why in plain words and what to try, from what the build
printed: "Another build is in the way", "The build couldn't find its tools", "It took too long", "The code doesn't
compile"… `fixes` are, in the order to offer them:

| Fix | Button | What it does |
|---|---|---|
| `retry` | Build again | `test.deliver` for the same target |
| `repair` | Fix testing | the `test.repair` action: stops builds that hang, Gradle's background processes and dev servers, reads the Mac's shell settings (PATH, JAVA_HOME, the Android SDK) again and looks at its tools again |
| `restart` | Restart Mindmill | [Restarting Mindmill from the phone](#restarting-mindmill-from-the-phone) |

While a target builds, offer "Stop" (the `test.stop` action) and "Show output" (`test.log`, which has what it has
printed so far). Asking `test.deliver` for a target that is building fails with a message saying what it is doing
and since when. Keep "Fix testing" and "Restart Mindmill" reachable on the Test screen even when nothing failed, in a
Troubleshooting section, for when it misbehaves in a way it can't tell.

| Event | Data | What to do |
|---|---|---|
| `test.delivery` | `id, scope, target, kind (apk/url/preview/testflight), title, created, number?, url? (kind url: open it), size?, platform? (android/ios), fixes?` (the build it is the fixed version of), `versionName?, versionCode?` (as in `test.status`) | `apk`: `test.download`, check the SHA-256, install with the package installer, then `test.installed`; a phone that asked for `fixes` with `test.fix` installs it by itself. `url`: open in the web view or browser; on an iPhone an `itms-services://` link installs an ad hoc build. `testflight` (iPhones only): the build was uploaded to TestFlight; open the TestFlight app (`url`, else `itms-beta://`). `preview`: open `preview.get` path `index.html` |
| `test.removed` | `id` | Drop that build from the list: removed with `test.remove`, or replaced by a newer build of its target |

### Meetings

| Method | Params | Result |
|---|---|---|
| `meeting.start` | `scope?`, `title?` | `meeting` (an entry id) |
| `meeting.line` | `meeting`, `text`, `speaker` (`Room`/`You`), `language?` | `added` |
| `meeting.note` | `meeting`, `text` | `added` |
| `meeting.stop` | `meeting` | `stopped`; the Mac writes suggestions for review (see below) |
| `meeting.get` | `meeting` | `title, notes, transcript[]{time, speaker, text}, summary?, state (live/summarising/done)`, `stage` (`prepare`/`live`/`summarizing`/`review`/`filed`), `review?` (in `review`, see below) |
| `meeting.review.set` | `meeting`, `item`, `accept` (boolean) | `accepted`: accept or reject one suggestion |
| `meeting.review.edit` | `meeting`, `item`, `text?`, `title?`, `summary?` | `saved`: `text` is the summary's or a part's text, or a proposal's body; `title` a part's topic or a proposal's title; `summary` a proposal's one line |
| `meeting.review.ask` | `meeting`, `text` (what was missed: "add what we said about X") | `asked`; the Mac looks again in the transcript and notes, adds what it finds as more suggestions, and sends `meeting.changed` |
| `meeting.file` | `meeting`, `keepTranscript?` (boolean, default true) | `filing`: creates the accepted suggestions only, and sends `meeting.changed` when done (`stage` `filed`) |
| `meetings.notes` | `scope?` (none: every project), `kind?`, `from?`, `to?` (ISO dates; `to` defaults to `from`), `query?`, `limit?` | `kinds[]{key, title, count}` (the kinds with notes within the dates and query, in order, `other` last; picking `kind` doesn't change them), `notes[]{id, title, date, start?, scope, kind, kindTitle, summary, notes, preview}` (newest first; only meetings with a summary or notes; `summary` and `notes` are Markdown, `preview` their first lines as plain text), `total`. `kind` is one of `standup, refinement, planning, retrospective, review, alignment, oneOnOne, other`, read from the meeting's title. Mac 2026-12-09 and later |
| `meeting.notes.save` | `id`, `summary?`, `notes?` (at least one) | `saved`, `note` (as in `meetings.notes`): writes the meeting's summary or notes; prep, questions and transcript stay |

Screenshots during a meeting go as `screen` binary frames; the Mac reads them for the notes.

The transcript is kept apart from the notes: `notes` and `summary` never contain it, and `transcript[]` has every
line (also after the meeting). After `meeting.stop` the Mac writes suggestions; nothing is saved into the meeting or
the knowledge base until the user accepts it. In `stage` `review`, `review` is
`{summary?{id, text, accepted}, parts[]{id, title, text, accepted}, proposals[]{id, project, section, kind?, title, summary, reason?, fromTranscript, accepted}, keepTranscript, looking, reply?}`:
`summary` the suggested notes (null for a meeting reviewed before this existed: its `summary` is edited in place),
`parts` what the conversation added that the notes don't have, each a topic, and `proposals` the entries to create
(`section` `decisions`, `facts`, `followups`, `ideas`, `architecture`, `references`, `notes` or `backlog`, with
`kind` `pbi`/`bug` for backlog). Every suggestion starts accepted. `item` names one: `summary`, a part's `id`
(`part:<n>`), or a proposal's `id`. `looking` is true while the Mac looks again, and `reply` says what the last look
found. `meeting.file` writes the accepted summary and parts as the meeting's summary, approves the accepted proposals
and drops the rest; accepted backlog items wait on the Mac to be created in the tracker.

### Push notifications

An iPhone can't keep the connection open in the background, so the Mac also tells it through Apple's push service
(APNs) when something needs the user. The Mac holds the APNs key (Settings → Remote: key file, key ID, team ID); the
phone only sends its device token.

| Method | Params | Result |
|---|---|---|
| `push.register` | `token` (APNs device token, hex), `environment` (`sandbox`/`production`), `topic` (the app's bundle id) | `registered`. `token: ""` stops pushes to this phone |

The Mac pushes, to registered phones that aren't connected right now, when a factory asks a
question, or a session starts to need the user. The payload's `aps.alert` has a title and body to show; `route` and
`id` say where tapping it leads (`test`, `factories`, `session` with `id`, `entry` with `id`). A Mac without a key
answers `push.register` with `registered: false` and a `message`; the phone carries on without push.

## Events

| Event | Data | What to do |
|---|---|---|
| `session.changed` | `id, count, busy, state` | If that session is open, `session.get` with `since` |
| `index.changed` | | Refresh lists on screen |
| `projects.changed` | | Projects, locations or scopes changed: `hello` again for `scopes[]`, and refresh an open project editor with `projects.config.get` |
| `factory.changed` | `id, status` | Refresh factory status (`action.run` `factories.status`) |
| `usage.changed` | as `usage.get` | Usage was reported, or a limit was reached or lifted: update the usage shown, and the limit banner and message boxes |
| `meeting.changed` | `meeting, state` | If that meeting is open, `meeting.get` |
| `voice.changed` | as `voice.config` | The voice settings or key changed on the Mac: use these from now on, and show which engine (`providerName`, or on the phone) the next conversation uses |
| `skills.changed` | | Skills, plugins or tools changed: refresh those lists |
| `network.changed` | | Owner's phones: people, join requests or connections changed; `network.get` again |
| `factories.changed` | | Guests: what they may see or do changed; `factories.shared` again |
| `join.decided` | as the `join` answer | Guests: the owner let them in or not |

## Action areas

Every action, by area, in the order `actions.list` gives them (`risk`: `read` changes nothing, `write` changes
Mindmill, `destructive` and `external` answer `needs_confirmation` first). A `?` marks an optional parameter; `scope`
means the current project when left out. Read `actions.list` at run time for the exact JSON schemas; this list is for
planning screens. Every result has `speech` (show it, or speak it when talking); the `data` that screens need is
described after the tables.

### Overview

| Action | Risk | Params | Does |
|---|---|---|---|
| `overview` | read | `scope?` | What needs the user now: proposed facts, open follow-ups, their work items, factories and sessions waiting. |
| `projects.list` | read |  | The user's projects (scopes) and which one is current. |
| `project.select` | write | `scope` | Make a project the current one on the Mac. |
| `app.show` | read | `screen`, `id?` | Bring the Mac app to the front on a screen, an entry, a factory or a session (`ready`: Build's Ready to Start). |
| `sync.all` | write |  | Sync everything: knowledge base, tracker, pull requests and calendar. |

### Knowledge

| Action | Risk | Params | Does |
|---|---|---|---|
| `knowledge.search` | read | `query`, `scope?` | Search facts, decisions, meetings, follow-ups and notes. |
| `entries.list` | read | `section`, `query?`, `tags?` (list), `limit?` (integer), `scope?` | Entries in one section, newest first. |
| `entry.read` | read | `id` | Read one entry (fact, decision, meeting, follow-up…) in full, to answer or summarise. |
| `entry.create` | write | `section`, `title`, `summary?`, `body?`, `tags?` (list), `fields?` (list), `scope?` | Write a new entry: a decision, fact, architecture note, idea, reference note… |
| `entry.update` | write | `id`, `title?`, `summary?`, `status?`, `field?`, `value?`, `body?`, `append?` | Change an entry: title, summary, status, a field, or its text (replace or add to the end). |
| `entry.delete` | destructive | `id` | Delete an entry from the knowledge base. |
| `entry.move` | write | `id`, `to` | Move an entry to another project. |
| `entry.tags` | write | `id`, `tags` (list) | Set an entry's tags. |
| `entry.scopes` | write | `id`, `scope`, `add` (boolean) | Add or remove another scope an entry belongs to. |
| `entry.share` | write | `id`, `shared` (boolean) | Share an entry with the team (into the repository's knowledgebase folder) or make it private. |
| `entry.ask` | read | `id` | Open the Ask window on the Mac about an entry. |

### Facts

| Action | Risk | Params | Does |
|---|---|---|---|
| `facts.list` | read | `scope?`, `limit?` (integer) | Confirmed facts, newest first. |
| `facts.proposed` | read | `scope?` | Proposed facts waiting for the user's yes or no. |
| `fact.approve` | write | `id` | Approve a proposed fact. |
| `fact.decline` | write | `id` | Decline a proposed fact. |
| `fact.propose` | write | `title`, `body?`, `reason?`, `scope?` | Propose a new fact for the user to approve. |
| `fact.links` | read | `id` | The facts linked to a fact. |
| `fact.link` | write | `id`, `other`, `remove?` (boolean) | Link two facts, or unlink them. |
| `fact.links.suggest` | write | `id` | Ask for links to other facts to be suggested (they show on the Mac). |
| `fact.change.resolve` | write | `id`, `how` (update/keep) | Answer a fact change: update the fact, or keep it as it is. |
| `fact.change.remove` | destructive | `id` | Answer a fact change with: no longer true. Removes the fact. |
| `quiz.round` | read | `count?` (integer), `scope?` | Make a few quiz questions from the facts, to check what the user remembers. |
| `quiz.answer` | write | `fact`, `correct` (boolean) | Record whether the user knew a fact in the quiz. |

### Follow-ups

| Action | Risk | Params | Does |
|---|---|---|---|
| `followups.list` | read | `filter?` (mine/waiting/all), `scope?` | Open follow-ups: on the user, waiting on others, or all. |
| `followup.create` | write | `title`, `kind?` (action/question), `owner?`, `due?`, `scope?` | Add a follow-up (an action or a question). |
| `followup.update` | write | `id`, `status?` (done/dropped/open), `note?`, `answer?`, `resolved_by?` | Change a follow-up: close it, drop it, reopen it, or add a note. |
| `followups.duplicates` | write | `scope?` | Look for duplicate follow-ups; proposals to merge show on the Mac. |
| `followup.merge` | destructive | `keep`, `other` | Merge one follow-up into another. |
| `followups.check` | write | `scope?` | Check whether open follow-ups were answered elsewhere (mail, chats, the tracker). |

### Discussions

| Action | Risk | Params | Does |
|---|---|---|---|
| `discussion.start` | write | `look_for`, `scope?` | Find a discussion in mail or chats and start tracking it. |
| `discussion.status` | write | `id`, `status` (open/parked/concluded), `outcome?` | Park, reopen or conclude a discussion. |
| `discussion.waiting` | write | `id`, `on` (me/others/nobody) | Say who a discussion waits on. |
| `discussion.refresh` | write | `id` | Check a discussion for new replies. |
| `discussion.file` | write | `id` | File what a discussion found into the knowledge base. |

### Ideas and Research

| Action | Risk | Params | Does |
|---|---|---|---|
| `idea.status` | write | `id`, `status` (new/exploring/shelved/done) | Set an idea's status. |
| `idea.turn` | write | `id`, `into` (backlog/fact/decision/followup/architecture/project) | Turn an idea into a backlog item, fact, decision, follow-up, architecture note or project. |
| `idea.brainstorm` | write | `id` | Brainstorm on an idea in a session. |
| `note.add` | write | `text`, `title?`, `scope?` | Write a note down. |
| `notes.list` | read | `scope?` | The user's open notes, newest first: `entries[]`. |
| `note.append` | write | `id`, `text` | Add to a note the user already has. |
| `tasks.list` | read | `scope?`, `kind?` (task/pbi/bug/feature/all, default task), `done?` (boolean) | Items in Mindmill's own tracker: `items[]{id, kind, title, state, parent}`. A scope tracked in Azure DevOps, Jira or GitHub answers that it uses the backlog actions. |
| `task.create` | write | `title`, `scope?`, `kind?` (task/pbi/bug/feature), `description?`, `parent?` (integer) | Add an item to Mindmill's own tracker: `id`. |
| `task.update` | write | `id` (integer), `scope?`, `state?`, `title?`, `description?` | Change an item in Mindmill's own tracker: `item`. |
| `note.discuss` | write | `id`, `spoken?` (boolean: the user talks out loud) | Talk a note through in its session: it summarises, asks the user to confirm and suggests where things belong. Returns `session`. |
| `note.sort` | write | `id` | Suggest where each part of a note belongs (facts, decisions, ideas, follow-ups…). Returns `session`. |
| `note.status` | write | `id`, `status` (open/filed) | Set a note's status. |
| `research.start` | write | `question`, `title?`, `work_item?` (integer), `entry?`, `scope?` | Start researching a question. |
| `research.continue` | write | `id` | Carry on with a research. |
| `research.finish` | write | `id` | Summarise a research so its takeaways can be filed. |
| `research.status` | write | `id`, `status` (open/review/done/parked) | Set a research's status. |

### References

| Action | Risk | Params | Does |
|---|---|---|---|
| `reference.save` | write | `title`, `url?`, `note?`, `kind?` (artifact/email/teams/web/document/file/note), `scope?` | Save a link or a note to References. |
| `reference.from_mail` | write | `look_for`, `kind?` (email/teams), `note?`, `scope?` | Find a mail or Teams chat and save it to References. |

### Reminders and Goals

| Action | Risk | Params | Does |
|---|---|---|---|
| `reminders.list` | read | `status?` (open/proposed/done/all) | The user's reminders. |
| `reminder.create` | write | `title`, `due?`, `note?`, `link?`, `scope?` | Add a reminder. |
| `reminder.update` | write | `id`, `status?` (open/proposed/done/dismissed), `due?` | Mark a reminder done, reopen, accept or dismiss it, or change its date. |
| `reminder.delete` | destructive | `id` | Delete a reminder. |
| `goals.list` | read |  | The user's goals and their latest progress. |
| `goal.create` | write | `title`, `horizon?`, `why?` | Add a goal. |
| `goal.status` | write | `id`, `status` (active/paused/achieved/dropped) | Set a goal's status. |
| `goal.progress` | write | `id`, `text` | Log progress on a goal. |
| `goal.coach` | write | `id`, `text` | Ask the goal coach something about a goal. |
| `goal.delete` | destructive | `id` | Delete a goal. |

### Today

| Action | Risk | Params | Does |
|---|---|---|---|
| `today.plan` | read | `day?` | The day's plan: what to do today, what to decide, and the side goal. |
| `today.check` | write | `item` (integer), `done` (boolean) | Tick an item of today's plan, or untick it. |
| `today.morning` | write |  | Run the morning routine: read mail and calendar and write today's plan. |
| `sync.calendar` | write |  | Sync the calendar into meetings now. Fails with a message when no calendar is connected. |
| `sync.email` | write |  | Read new mail for reminders now. |

### Meetings

| Action | Risk | Params | Does |
|---|---|---|---|
| `meetings.list` | read | `day?`, `scope?` | Meetings on a day, with their notes' status. |
| `calendar.upcoming` | read | `days?` (integer), `scope?` | Calendar meetings coming up, and the one running on the Mac. |
| `meeting.create` | write | `title`, `date`, `start?`, `attendees?` (list), `scope?` | Plan a meeting for later. |
| `meeting.prepare` | write | `meeting` | Prepare a meeting with the brain: questions and what to know, in its window on the Mac. |
| `meeting.mac.start` | write | `event?`, `title?`, `transcribe?` (boolean), `scope?` | Start a meeting on the Mac now: opens its window, takes notes and transcribes live. |
| `meeting.mac.note` | write | `text`, `meeting?` | Add a note to the meeting running on the Mac. |
| `meeting.mac.transcribe` | write | `on` (boolean), `meeting?` | Turn live transcription on or off in the meeting on the Mac. |
| `meeting.mac.stop` | destructive | `meeting?` | End the meeting on the Mac and write its summary and proposals. |
| `meeting.mac.file` | write | `meeting?` | File a reviewed meeting: its summary and the proposals left ticked. |
| `meeting.mac.status` | read | `meeting?` | The meeting open on the Mac: its stage, transcript and notes. |

### Backlog

| Action | Risk | Params | Does |
|---|---|---|---|
| `backlog.list` | read | `mine?` (boolean), `state?`, `scope?` | Work items (PBIs and bugs) from the tracker. |
| `workitem.get` | read | `id` (integer), `scope?` | One work item in full. |
| `workitem.search` | read | `query` | Find work items in the tracker, finished ones too. |
| `workitem.create` | external | `title`, `kind?` (pbi/bug), `description?`, `sprint?` (current/next/none), `scope?` | Create a work item in the tracker. |
| `workitem.update` | external | `id` (integer), `state?`, `assignee?`, `sprint?`, `comment?`, `scope?` | Change a work item's state, assignee or sprint, or add a comment. |
| `workitem.tasks` | external | `ids` (list), `state` (New/In Progress/Done) | Set the state of tasks under a work item. |
| `workitem.implement` | external | `id` (integer), `mode?` (ask/guided/fast), `strategy?`, `scope?` | Start implementing a work item in a Build session (moves it to in progress). `ask`: the session reads the project's instructions, skills and commands first and asks the user how to start, with a choices block. Left out, the project decides: `ask` when its repository has ways of its own to start work (skills or commands but no `implement` skill, or instructions that start sessions of their own), else `guided`. Sessions it starts show under it, and it leads them. |
| `workitem.session` | write | `id` (integer), `scope?` | Open a Build session for a work item without a first message: the one already on it, else a new one. Data `session` (its id). |
| `workitem.tags.align` | external | `id` (integer), `scope?` | Write a work item's aligned Mindmill tags to the tracker. |
| `backlog.proposed` | read | `scope?` | Backlog items proposed in the knowledge base, not yet in the tracker. |
| `backlog.propose` | write | `title`, `details?`, `bug?` (boolean), `source?`, `scope?` | Propose a PBI or bug in the knowledge base (not yet in the tracker). |
| `backlog.create` | external | `id`, `sprint?` (current/next/none), `parent?` (number or none), `related?` (strings), `not_duplicate?` (boolean) | Create a proposed backlog item in the tracker, linked to its parent (the entry's, else the one its text or source names) and as Related to its `related` items. Refused while it may duplicate an existing item, unless `not_duplicate` (which records it). |
| `backlog.duplicates` | read | `id?`, `scope?` | Check the proposals waiting to be created against the tracker, created entries and each other: `proposals[]` as in `kb backlog duplicates --json` (`verdict` likely/possible/none, `matches[]`), plus `notes[]`. |
| `backlog.link` | external | `ids` (strings), `parent?` (number or none), `related?` (strings), `scope?` | Set the parent and Related links of created items (backlog entry ids or work item numbers) in the tracker and the entries; several ids are linked to each other. |
| `backlog.drop` | external | `id`, `of`, `comment?` (boolean) | Drop a proposal as a duplicate of `of` (a work item number or entry id); `comment` adds its notes to that item first. |
| `backlog.reject` | destructive | `id` | Reject a proposed backlog item. |
| `work.startable` | read | `owner?` (me/meAndUnassigned/everyone), `types?` (list of pbi, bug, task), `scope?` | What can be started now: work in the current sprint nobody has started and no session works on. Left out, `owner` and `types` are the filter last used on the Mac for that scope. |

### Sprints

Sprint awareness works for Azure DevOps and Mindmill's own tracker. Jira and other trackers reached through Claude
show as `reachable: false`, `state: unknown`: Mindmill can't read their sprints, so these actions refuse them and the
Mac offers a Plan session that reviews the sprint with Claude's connector instead.

| Action | Risk | Params | Does |
|---|---|---|---|
| `sprint.status` | read | `scope?` | Each tracker's previous, current and next sprint; whether a new sprint started or the last one ended with none after it; and a sprint review waiting. Without `scope`, every tracker. |
| `sprint.review` | read | `owner?` (me/meAndUnassigned/everyone, default me), `scope?` | What the previous sprint (or the one whose review is waiting) left unfinished, each item with a suggested decision. |
| `sprint.apply` | external | `decisions?` (list of `id:action`), `accept_suggestions?` (boolean), `owner?`, `scope?` | Carry out decisions in the tracker. `action` is `done`, `resolved`, `move` (to the new sprint), `backlog`, `remove`, `keep` or `state:<name>`. With `accept_suggestions`, every other item `owner` shows gets its suggestion. Open tasks move with their item and are finished with it. Each item is applied on its own. |
| `sprint.create` | write | `name?`, `start?`, `finish?` (YYYY-MM-DD), `scope?` | Add the next sprint to Mindmill's own tracker: by default the same length as the last, starting the day after it ends (today if that has passed), its number one up. Azure DevOps answers with where to add it. |
| `sprint.dismiss` | write | `how` (not_now/done), `scope?` | Put the waiting review off until tomorrow, or mark it done. |

### Pull Requests

| Action | Risk | Params | Does |
|---|---|---|---|
| `prs.list` | read |  | The user's open pull requests: comments, approvals and what blocks completing. |
| `prs.reviews` | read |  | Pull requests waiting for the user's review: `reviews[]{id, title, repo, url, author, draft, required, project, session?}` (`session`: the review session, once started). |
| `pr.review` | write | `id` | Start a session that reviews the pull request, or return the one that does: `session`. It asks the user before posting any comment or vote. |
| `pr.get` | read | `id` (integer) | One pull request with its comment threads. |
| `pr.comment` | external | `id` (integer), `text` | Post a new comment on a pull request. |
| `pr.reply` | external | `id` (integer), `thread` (integer), `text`, `resolve?` (boolean) | Reply on a comment thread, and resolve it if asked. |
| `pr.thread` | external | `id` (integer), `thread` (integer), `status` (fixed/wontFix/closed/active) | Set a comment thread's status. |
| `pr.approve` | external | `id` (integer) | Approve a pull request. |
| `pr.vote` | external | `id` (integer), `vote` (approve/approve-with-suggestions/wait-for-author/reject/reset) | Vote on a pull request. |
| `pr.complete` | external | `id` (integer), `auto?` (boolean), `strategy?` (squash/noFastForward/rebase/rebaseMerge), `delete_branch?` (boolean), `complete_work_items?` (boolean), `message?` | Complete (merge) a pull request now, or set it to complete by itself when ready. |
| `pr.autocomplete.cancel` | external | `id` (integer) | Cancel a pull request's auto-complete. |
| `pr.comments.handle` | write | `id` (integer), `mode?` (withMe/simpleOnly/all) | Have a session work through a pull request's comments. |
| `pr.conflicts` | write | `id` (integer) | Have a session resolve a pull request's merge conflicts. |
| `pr.build.fix` | write | `id` (integer) | Have a session fix a pull request's failed build. |
| `pr.build.rerun` | external | `id` (integer) | Run a pull request's build again. |

### Factories

| Action | Risk | Params | Does |
|---|---|---|---|
| `factories.status` | read |  | Each software factory: running, paused or stopped, what it works on, progress and open questions. |
| `factory.get` | read | `factory` | A factory's whole configuration and state. |
| `factory.board` | read | `factory`, `refresh?` (boolean) | A factory's board: each work item's lane (Up next, Working, Needs you, In review, Done), why one needs the user, and whether its code is in main yet or waits in a pull request or on a branch. |
| `factory.create` | write | `name`, `scopes?` (list), `assigned_to_me?` (boolean), `unassigned?` (boolean), `pbis?` (boolean), `bugs?` (boolean), `sprint?` (current/currentAndNext/any), `resume_started?` (boolean), `new_work_items?` (never/propose/create), `questions?` (whenUnsure/checkpointsOnly/never), `strategy?`, `checkpoints?` (list), `open_prs?` (boolean), `complete_prs?` (boolean), `merge_to_main?` (boolean), `max_parallel?` (integer), `hours?` (number), `until?` | Make a new software factory. It doesn't start until asked. |
| `factory.update` | write | `factory`, `name?`, `scopes?` (list), `assigned_to_me?` (boolean), `unassigned?` (boolean), `pbis?` (boolean), `bugs?` (boolean), `sprint?` (current/currentAndNext/any), `resume_started?` (boolean), `new_work_items?` (never/propose/create), `questions?` (whenUnsure/checkpointsOnly/never), `strategy?`, `checkpoints?` (list), `open_prs?` (boolean), `complete_prs?` (boolean), `merge_to_main?` (boolean), `max_parallel?` (integer), `hours?` (number), `until?` | Change any of a factory's settings or its name. |
| `factory.duplicate` | write | `factory`, `name?` | Copy a factory with its settings. |
| `factory.delete` | destructive | `factory` | Delete a factory (stopping it first if it runs). |
| `factory.start` | write | `factory` | Start (or start again) a software factory. |
| `factory.pause` | write | `factory` | Pause a factory: it takes no new work items, and its sessions stop where they are. |
| `factory.resume` | write | `factory` | Resume a paused factory: its sessions carry on where they stopped. |
| `factory.stop` | destructive | `factory` | Stop a factory: it starts nothing new and its sessions finish the step they're on. |
| `factory.settings` | write | `factory`, `max_parallel?` (integer), `questions?` (whenUnsure/checkpointsOnly/never), `hours?` (number) | Change how a factory runs. |
| `factory.answer` | write | `question`, `answer` | Answer a question a factory asked. |
| `factory.question.skip` | write | `question` | Let the factory decide a question itself. |
| `factory.item.skip` | write | `factory`, `work_item` (integer) | Skip a work item for this run of a factory. |
| `factory.item.requeue` | destructive | `factory`, `work_items?` (list), `all?` (boolean), `note?`, `keep_work?` (boolean) | Put a factory's work items back in Up next to start again (reset or restart them), from Working, Needs you, In review or Done. Their sessions stop and are archived, their open questions go, the tracker shows them as New, and the next session starts with the note. Branches and pull requests stay; the reply names the open ones. |

### Strategies

| Action | Risk | Params | Does |
|---|---|---|---|
| `strategies.list` | read |  | The strategies a Build session or factory can follow. |
| `strategy.get` | read | `slug` | One strategy in full. |
| `strategy.save` | write | `slug?`, `title`, `summary?`, `instructions`, `model?` | Write a strategy of the user's own, or change one. |
| `strategy.delete` | destructive | `slug` | Delete a strategy of the user's own (a changed built-in goes back to the original). |
| `strategy.draft` | write |  | Draft a new strategy together with the brain in a session. |

### Sessions

| Action | Risk | Params | Does |
|---|---|---|---|
| `sessions.list` | read |  | Plan and Build sessions, and which ones wait for the user. |
| `session.read` | read | `id`, `last?` (integer) | The latest messages of a session. |
| `session.start` | write | `space` (plan/build), `message`, `title?`, `strategy?`, `scope?` | Start a Plan or Build session with a first message; for deeper work like planning or implementing. |
| `session.lead` | write | `brief`, `title?`, `strategy?`, `helpers?` (integer), `scope?` | Start a Build lead session that splits the work over helper sessions. |
| `session.send` | write | `id`, `text` | Send a message to a session. |
| `session.stop` | destructive | `id` | Stop what a session is doing. |
| `session.retry` | write | `id` | Send a session's last message again after it failed. |
| `session.allow` | write | `id` | Allow what a session was refused, for that session. |
| `session.strategy` | write | `id`, `strategy` | Give a session a strategy, or take it away. |
| `session.to_build` | write | `id` | Move a Plan session to Build. |
| `session.archive` | write | `id`, `archived?` (boolean) | Archive a session, or take it out of the archive. |
| `session.delete` | destructive | `id` | Delete a session (stopping it first). |

### Testing

| Action | Risk | Params | Does |
|---|---|---|---|
| `test.status` | read | `scope?` | Testing set-up and the latest test delivery for a project. |
| `test.detect` | write | `scope?` | Look for what can be tested in a project again (apps, web, services); data `targets[]{id, type, title}`. A project-wide scope covers its scopes' repositories. |
| `test.check` | write | `scope?` | Check this Mac's tools and the project's compatibility for testing again. |
| `test.deliver` | write | `target`, `scope?`, `session?` (the Build session whose version to build, from `test.sources`; absent: the latest main, or the Mac's own copy, as `test.sources` `local` says) | Build a test target and deliver it: to the phone, a preview, a link. A Build session's "Test" button, and the Test screen's "Build" for a target that is `ready` with no `unavailable`. The answer comes when the build is done, often minutes later: wait up to 45 minutes. Meanwhile `test.status` lists the delivery with `state: building` |
| `test.fix` | write | `delivery?` (default: the project's latest build, when it went wrong), `scope?`, `text?`, `new?` (boolean) | Have a session fix a test build that failed or wouldn't install; when it's done, the build is made and delivered again. Data `session, title, continued` |
| `test.server.stop` | destructive | `id` | Stop a running dev server. |
| `test.stop` | destructive | `target`, `scope?` | Stop the build of a target that is running; the delivery ends as `failed`, "You stopped it". |
| `test.repair` | write | `scope?` | Fix testing when it misbehaves: stop builds that hang and Gradle's background processes, stop dev servers, read the Mac's shell settings again and look at its tools again. Says what it did. |

### Projects

| Action | Risk | Params | Does |
|---|---|---|---|
| `scans.list` | read |  | Project scans and what they found. |
| `scan.start` | write | `scopes?` (list), `kinds?` (list), `sources?` (list), `focus?` | Scan projects for facts, decisions, architecture and more. |
| `scan.stop` | destructive | `id` | Stop a scan. |
| `scan.apply` | write | `id`, `findings?` (list) | Add a scan's findings to the knowledge base. |
| `repos.pull` | write | `scope?` | Pull the latest of a project's repositories (fast-forward only). |
| `people.list` | read | `query?` | People Mindmill knows: names, emails. |
| `people.refresh` | write |  | Read the people directory again. |

### Settings

| Action | Risk | Params | Does |
|---|---|---|---|
| `settings.get` | read |  | Mindmill's settings: the AI brain and models, voice, meetings, calendar and general ones. |
| `settings.ai` | write | `task` (brain/work/ask/meetings/voice/background/calendar), `model?`, `provider?` | Choose the brain or the model for a task. |
| `settings.voice` | write | `engine?` (keyless/api), `rate?` (number), `language?` (auto/da-DK/en-US), `barge_in?` (boolean) | Change voice settings. |
| `settings.meetings` | write | `language?`, `microphone?` (boolean), `computer_audio?` (boolean) | Change how meetings are transcribed. |
| `settings.general` | write | `appearance?` (system/light/dark), `open_in?` (""/plan/build), `morning?` (boolean), `calendar_minutes?` (integer) | Change general settings. |
| `app.mode` | write | `mode` (plan/build) | Switch the Mac app to Plan or Build. |

### Data the screens need

Lists of entries use the entry summary of `entries.list` (`id, section, scope, title, date, summary, tags[], fields{}`).

| Action | `data` |
|---|---|
| `overview` | `scope, proposedFacts, followupsMine, followupsWaiting, workItems, factoriesRunning, factoryQuestions, sessionsWaiting[]` (sessions as in `sessions.list`) |
| `entries.list`, `knowledge.search`, `facts.*`, `followups.list`, `meetings.list`, `backlog.proposed`, `fact.links` | `entries[]` |
| `entry.read` | `id, title, body` |
| `entry.create`, `reference.save` | `id` |
| `reminders.list` | `reminders[]`: `id, title, due, status (open/proposed/done/dismissed), note, scope?, link?` |
| `goals.list` | `goals[]`: `id, title, horizon, status (active/paused/achieved/dropped), lastProgress?, openSuggestions` |
| `today.plan` | `day, today[], toDecide[], sideGoal[]`, each `{item, text, done, notRelevant, scope?, ref?}`; tick with `today.check` `item` |
| `quiz.round` | `questions[]`: `fact, question, answer` (show the question, reveal the answer, then `quiz.answer`) |
| `backlog.list`, `workitem.search` | `items[]` as in `tracker.items` |
| `work.startable` | `owner`, `items[]`: `id, kind (pbi/bug/task), title, state, assignee, mine, scope, sprint, parent?` (a task's PBI or bug); start one with `workitem.implement` |
| `sprint.status` | `trackers[]`: `key, kind, scopes[], reachable, state (running/between/ended/upcoming/none/off/unknown), current?, previous?, next?` (each `{name, path, start, finish}`), `days_since_end?, can_create, create_url, note`; `reviews[]`: `key, sprint, target?` |
| `sprint.review` | `key, sprint, target?, backlog` (where "no sprint" is), `items[]` as in `tracker.items` plus `suggestion{decision, reason, code}` (`code` is the `sprint.apply` action) |
| `sprint.apply` | `results[]`: `id, ok, message` |
| `sprint.create` | `name, path, start, finish` |
| `prs.list` | `prs[]`: `id, title, repo, repo_id, scope, url, draft, author, source, target, created, merge_status, auto_complete, reviewers[]{name, vote, required, vote_name}, work_items[], open_threads, threads_total, policies[], blockers[], strategies[], keep_branch` (snake case, as `kb pr list --json`; ready to complete when `blockers` is empty) |
| `pr.get` | the same for one, plus `description` and `threads[]{id, status (active/pending/fixed/wontFix/closed/byDesign), file, line, published, comments[]{id, author, content, date}}` (`file` empty: a general comment) |
| `factories.status` | `factories[]`: `id, name, scopes[]` (scope ids it works in), `status (never/running/paused/windingDown/stopped), progress?, maxParallel, questionsMode, tasks[]{workItem, title, session, milestone?}, questions[]{id, text, options[], workItem?}, lanes{working, needsYou, review, done}` (how many items are in each lane), `mainText?` (what's in the default branch, as `factory.board`'s `main.text`, once the board has been loaded) | With `params.scope` (Mac 2026-12-08 and later), only the factories working in that scope or in one it includes: pass the selected project so only its factories show. `windingDown` ("Finishing up": no new work, sessions finish their step) offers Keep Running (`factory.start`: the run goes on) and Stop Now (`factory.stop`: while finishing up it stops at once, sessions where they are)
| `factory.board` | see [Factory board](#factory-board) |
| `factory.get` | one of those plus `rules{}` (as in the factory editor) and `problems[]` |
| `factory.create`, `factory.duplicate` | `id` (`factory.create` also `problems[]`: it is made even when it can't start yet) |
| `strategies.list` | `strategies[]`: `slug, title, summary, origin (builtIn/custom/override), model, sessions, spawns`; `strategy.get` adds `instructions` |
| `sessions.list` | `sessions[]` as the `sessions.list` method |
| `session.read` | `items[]`: `role, text, at?` |
| `scans.list` | `scans[]`: `id, scope, kinds[], running, failed, note, findings[]{id, kind, title, summary, status}` |
| `people.list` | `people[]`: `name, email` |
| `settings.get` | `ai{brain, tasks{<task>: {title, provider, model}}, providers[]{id, name, models[]}}`, `voice{engine, provider?, rate, language, bargeIn, confirmsRisky}`, `meetings{language, languages[]{id, name}, microphone, computerAudio}`, `general{appearance, openIn, morning, calendarMinutes}`, `remote{enabled, port, phones[]}` |
| `test.status`, `test.check` | as the `test.status` method |
| `test.detect` | `targets[]`: `id, type, title` |
| `fact.links.suggest` | `suggestions[]`: `id, why, title` (link one with `fact.link`); answered once the brain has looked. The Mac answers at once and shows them beside the fact |
| `followups.duplicates` | `proposed` (how many merges it proposed; they wait under Follow-ups, `followup.merge` keeps one) |
| `entry.ask`, `meeting.prepare`, `research.start` | `session` (the Plan session it started; `research.start` also `id`, the research entry). On the Mac `entry.ask` opens the Ask window and `meeting.prepare` the meeting window instead |
| `entry.move` | `id` (the entry's new id) |
| `backlog.propose` | `id` (the proposal) |
| `backlog.create` | `id, url` of the work item (the Mac answers before it is created) |
| `calendar.upcoming` | as under Meetings on the Mac; `open` is always false where no meeting window exists |

Tasks for `settings.ai`: `work`, `ask`, `meetings`, `voice`, `background`, `calendar`, or `brain` (then `provider`).
An empty `model` goes back to the default. Turning confirmations off is only possible on the Mac (Settings → Voice).

### Meetings on the Mac

The Mac runs the meeting itself (its microphone and computer audio, live transcription, the meeting window), as when
the user presses Start and Transcribe in the meeting window. For a meeting heard by the phone, use the `meeting.*`
methods above instead.

| Action | `data` |
|---|---|
| `calendar.upcoming` | `events[]`: `{id, title, scope, date, start, end, attendees[], online?, status (scheduled/prepared/live/review/filed/cancelled), open}` sorted by date and start (`open`: its window is open on the Mac); `next` (the id of the one running, else the next to start; may be null) |
| `meeting.mac.start` | `meeting, title, transcribing` |
| `meeting.mac.note`, `meeting.mac.stop`, `meeting.mac.file` | `meeting` (`stop` also `stage`) |
| `meeting.mac.transcribe` | `transcribing` |
| `meeting.mac.status` | `meeting, title, stage (prepare/live/summarizing/review/filed), transcribing, lines, notes, started?, transcript[]{time, speaker, text}` (the last 40 lines), `proposals[]` (entries, in `review`); `{}` when no meeting is open |
| `meeting.create` | `meeting` |

`meeting.mac.start` without `event` starts a new meeting now ("Quick chat 14:05" unless `title` is given); with
`event` it starts that calendar meeting. It transcribes unless `transcribe` is false; when the user hasn't turned the
Mac's reminder off, `speech` ends with "Tell everyone it's being transcribed." `meeting?` left out in the others means
the meeting running on the Mac (the most recent when several are open). After `meeting.mac.stop` the stage is
`summarizing` and then `review`: show `meeting.mac.status` `proposals`, then `meeting.mac.file` files the summary and
the proposals (all are kept; untick them on the Mac to leave some out). To review each suggestion from the phone, open
the meeting with `meeting.get` and use `meeting.review.*` and `meeting.file`. The `meeting.changed` event fires for these
too. Past meetings: `meetings.list` (a day), `entry.read`, and the `meeting.get` method.

### Navigation

`app.show` `screen` is one of: `today`, `timeline`, `project`, `sessions`, `reminders`, `goals` (`id?`: a goal to select), `prs`, `overview`,
`decisions`, `meetings`, `facts`, `architecture`, `followups`, `backlog`, `discussions`, `ideas`, `research`,
`references`, `inbox`, `build`, `factory` (`id`: a factory id or name), `session` (`id`), `test` (`id`: a scope),
`strategies` (`id`: a slug to select), `settings` (`id`: `general`, `appearance`, `knowledgeBase`, `ai`, `meetings`,
`sources`, `connections`, `voice`, `remote`, `shortcuts`, `about`), `entry` (`id`: an entry id), `meeting` (`id`: opens
its window), `ask` (`id?`: the scope to ask in), `assistant`. It brings Mindmill on the Mac to the front there: for "show me the backlog" said to
the Mac, or a "Show on Mac" button on the phone.
