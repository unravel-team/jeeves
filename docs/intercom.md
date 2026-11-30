# Local intercom protocol (v1)

`jeeves intercom listen` registers one identity. If the broker is not running, the listener starts it. Use `jeeves intercom broker` to run it in the foreground. Both commands use the selected home. The address is `<base_state>/intercom/broker.sock`, even for deputies and workers. Choose a short state path that fits a Unix socket address.

The broker holds `broker.lock` until exit. `broker.pid` records its process ID. A leftover PID or lock file does not prove that the process is alive. Only the lock holder can replace a stale socket. The broker refuses to replace a regular file or symlink. The broker directory must be private (0700). The socket and listener tokens use mode 0600. The protocol assumes processes under the same account trust each other. A sender name is not task authority.

## Register and receive

Send one UTF-8 JSON object followed by LF. Each frame must be smaller than 256 KiB. Supply a numeric version on every request. The first frame on a new connection has a five-second deadline.

```json
{"v":1,"op":"register","session_id":"review-1","name":"review","cwd":"/work/review","kind":"worker","pid":1234}
```

On success the broker returns `{"v":1,"ok":true,"token":"…"}`. Keep the token private. Leave the registration socket open for incoming messages. Do not send another request on this socket. Names and IDs share a namespace. A new listener cannot claim a live peer's name or ID.

## Send commands

Open a new socket for each command. Read one response, then close it. Use the token from registration. The broker derives the sender from that token.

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

The CLI listener appends events to its own `intercom/inbox.jsonl`. `events --follow` and `events --wait` use the existing durable cursor. For a worker, the three `JEEVES_WORKER_*` identity fields select its scope. When the owner exits, the listener stops. A Pi launch currently has no native messaging extension. Do not use the coordinator's listener as a substitute.
