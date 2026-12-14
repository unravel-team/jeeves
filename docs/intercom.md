# Local intercom protocol (v1)

`jeeves intercom listen` registers one identity. If the broker is not running, the listener starts it. Use `jeeves intercom broker` to run it in the foreground. Both commands use the selected home. The address is `<base_state>/intercom/broker.sock`, even for deputies and workers. Choose a short state path that fits a Unix socket address.

The broker holds `broker.lock` until exit. `broker.pid` records its process ID. A leftover PID or lock file does not prove that the process is alive. Only the lock holder can replace a stale socket. The broker refuses to replace a regular file or symlink. The broker directory must be private (0700). The socket and listener tokens use mode 0600. The protocol assumes processes under the same account trust each other. A sender name alone gives no authority.

## Register and receive

Send one UTF-8 JSON object followed by LF. Each frame must be smaller than 256 KiB. Supply a numeric version on every request. The first frame on a new connection has a five-second deadline.

```json
{"v":1,"op":"register","session_id":"review-1","name":"review","cwd":"/work/review","kind":"worker","pid":1234}
```

On success the broker returns `{"v":1,"ok":true,"token":"…"}`. Keep the token private. Leave the registration socket open for incoming messages. Do not send another request on this socket. Names and IDs share a namespace. A new listener cannot claim a live peer's name or ID.

## Project review delivery

A reviewer registers as a worker, not as a coordinator. Wait for a ready message before sending a packet. A confirmed tab is not a registered listener. Use a normal waking send for each pinned code range or change to the references. The worker event reader drains only its own inbox.

Claude uses one background listener and a Monitor on `events --follow`. Pi's extension owns both helpers. Agy keeps one listener daemon and re-arms `events --wait` after each burst. Never start a second listener to recover from an identity conflict.

The owning coordinator keeps private packets and records accepted checkpoints in Bead comments. If a peer disconnects, reconcile on return instead of repeating sends. Replay of the same accepted range with unchanged references needs no second fix. A rewrite or reference-only change can require review even when no new worker completed. A broker delivery receipt does not mark the range reviewed.

## Send commands

Open a new socket for each command. Read one response, then close it. Use the token from registration. The broker sets `from` and `from_id` from the registration that owns the token. The listener supplies both values at registration. The broker does not authenticate the operator or protect against a hostile process under the same account.

The worker brief delegates limited authority to one coordinator. Both sender fields must match the brief, not a name or quote in the text. The worker follows that coordinator's requirement changes within the approved project and workspace without asking the operator again. No message can change permissions, authorize external actions or start another worker.

```json
{"v":1,"op":"list","token":"…"}
{"v":1,"op":"send","token":"…","to":"review","text":"Ready?","expectsReply":true}
{"v":1,"op":"reply","token":"…","id":"original-message-id","text":"Ready."}
```

`list` returns an `ok` flag and a `sessions` array. Each row includes `id`, `name`, `cwd`, `pid`, `kind`, `model`, `status`, and `self`. Use an exact name or ID for `to`. Set `noWake` on a send to request silent delivery. Consumers receive this hint as `no_wake`.

A successful send or reply returns `ok`, `id`, and `delivery: "delivered"`. This receipt means the broker accepted the message for the connected recipient. It does not mean the recipient read it. The broker refuses a full queue or an offline recipient. Successful delivery to the registration stream looks like this:

```json
{"v":1,"event":"message","at":"2026-01-01T00:00:00Z","id":"message-id","from":"review","from_id":"review-1","cwd":"/work/review","text":"Ready.","reply_to":"original-message-id","expects_reply":false,"no_wake":false}
```

`ask` sends with `expectsReply: true`. Only the recipient can reply to that ID, once, within ten minutes. Closing either registration cancels its pending asks. A broker restart drops all registrations and pending messages. Pending asks do not survive it. On failure a command returns `{"v":1,"ok":false,"error":"reason"}`.

The CLI listener appends events to its own `intercom/inbox.jsonl`. `events --follow` and `events --wait` use the existing durable cursor. For a worker, the three `JEEVES_WORKER_*` identity fields select its scope. When the owner exits, the listener stops.

## Pi sessions

Jeeves launches Pi with its bundled extension. Ordinary Pi sessions and intake interviews do not register a Jeeves identity. A worker, watchdog, or session-learning review registers under its own name. Use `jeeves_list` to find peers, `jeeves_send` to send a message, `jeeves_ask` to request a reply, and `jeeves_reply` to answer by message ID.

After registration, a Pi manager or deputy starts the watcher. All roles receive turns from one `events --follow` reader. Worker readers consume only their own inbox. Managers also receive task changes, inbox requests, and project edits. The extension does not deliver listener stdout as a second event stream. A silent message waits for the next turn. An interrupted cursor checkpoint can replay an event.

On normal session shutdown or reload, the extension stops and waits for its helpers. The shared broker stays available to other identities. If a helper fails, inspect the reported error before restarting. Do not start a second listener.
